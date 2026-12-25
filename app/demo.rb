# frozen_string_literal: true

module RipStation
  # The demo never opens a Windows device, NAS, or external program.
  class Demo
    MODELS = { 'X' => 'LG BH16NS55', 'Y' => 'ASUS BW-16D1HT', 'Z' => 'Pioneer BDR-212' }.freeze
    PROCESSES = ['Audio Helper.exe', 'Encoder.exe', 'Player & Monitor.exe'].map { |file| "C:\\Sample Tools\\#{file}" }.freeze
    USAGE = { cpu_percent: 28, ram_percent: 38, ram_used: 6 * 2**30, ram_total: 16 * 2**30,
              gpus: [{ name: 'Intel UHD Graphics', percent: 62 }, { name: 'NVIDIA GPU', percent: 7 }] }.freeze

    IMAGES = ['Sample Film (2024).iso', 'Sample 3D.iso', 'Sample DVD.iso'].freeze
    MOVIES = { 'Sample Blu-ray (2024)' => 'bluray_video', 'Sample 3D (2024)' => 'bluray_3d',
               'Sample UHD (2024)' => 'bluray_uhd', 'Sample DVD (2024)' => 'dvd_video' }.freeze

    def self.folder_kind(root)
      _, kind = MOVIES.find { |name, _| name.casecmp?(root.split('\\').last) }
      kind
    end

    def self.scan_movies(folder, recursive)
      path = folder.delete_suffix('\\')
      if path.casecmp?('D:') && recursive
        return scan_movies('D:\Images', true) + scan_movies('D:\Movies', true)
      end
      found = []
      if path.casecmp?('D:\Images') || path.downcase.end_with?('\films')
        found = IMAGES.map { |name| { source: path + '\\' + name } }
      end
      if recursive && (path.casecmp?('D:\Movies') || path.downcase.end_with?('\films'))
        MOVIES.each { |name, kind| found << { source: path + '\\' + name, folder_kind: kind } }
      end
      found
    end

    def initialize
      @media = {}
      @images = { 'V' => 'D:\Images\Sample ISO.iso' }
      insert('X', 'bluray_video', 'Sample Film', 0.614)
      insert('Y', 'audio', 'Sample Album', 0.327)
    end

    def available
      MODELS.keys
    end

    def mounted_drives
      @images.keys
    end

    def drive_present?(letter)
      MODELS.key?(letter) || @images.key?(letter)
    end

    def browse_isos(path, offset)
      folders = { '' => ['D:\\'], 'D:\\' => ['Images'],
                  'D:\Images' => IMAGES }
      name = folders.keys.find { |folder| folder.casecmp?(path) }
      raise Problem, 'Choose a simulated folder or paste an ISO path.' unless name
      rows = folders.fetch(name).map do |entry|
        entry.end_with?('.iso') ? { name: entry, folder: false, bytes: 42_000_000_000 } : { name: entry, folder: true }
      end
      { path: name, parent: name == 'D:\Images' ? 'D:\\' : '', entries: rows.drop(offset), total: rows.size }
    end

    def scan_isos(folder, recursive, limit)
      browse_isos(folder, 0)[:entries].flat_map do |entry|
        path = folder.delete_suffix('\\') + '\\' + entry[:name]
        entry[:folder] ? (recursive ? scan_isos(path, true, limit) : []) : [path]
      end
    end

    def mount_iso(path)
      letter = @images.key(path)
      return iso_image(letter).merge(created: false) if letter
      letter = ('E'..'W').find { |key| !drive_present?(key) }
      raise Problem, 'No free drive letter' unless letter
      @images[letter] = path
      iso_image(letter).merge(created: true)
    end

    def iso_image(letter)
      { letter: letter, path: @images.fetch(letter) { raise Problem, 'No ISO mounted on this drive' } }
    end

    def unmount_iso(letter, path)
      raise Problem, 'The mounted ISO changed' unless @images[letter] == path
      @images.delete(letter)
    end

    def insert(letter, kind, label = 'Sample Disc', start = 0)
      raise Problem, 'Unknown demo disc' unless TYPES.include?(kind)
      raise Problem, 'Eject the current disc first' if @media[letter]
      size = { 'bluray_video' => 46_080, 'bluray_3d' => 46_080, 'bluray_uhd' => 91_000, 'bluray' => 23_842,
               'audio' => 702, 'mixed' => 698, 'cd' => 644, 'vcd' => 702 }.fetch(kind, 4350)
      @media[letter] = { letter: letter, kind: kind, label: label, size: size * 1_048_576, id: SecureRandom.hex(4), start: start }
    end

    def probe(letter)
      if (path = @images[letter])
        title = path.split('\\').last[0...-4]
        kind = case title
               when /3D|Sample ISO/i then 'bluray_3d'
               when /DVD/i then 'dvd_video'
               else 'bluray_video'
               end
        return ['Virtual DVD-ROM', { letter: letter, mounted: true, kind: kind, label: title,
                                     size: 40_000 * 1_048_576, id: path, start: 0.995 }]
      end
      return ['Unmounted ISO', nil] unless MODELS.key?(letter)
      [MODELS.fetch(letter), @media[letter]]
    end

    def eject(letter)
      @media.delete(letter)
    end

    def run(disc, cfg, cancel, &progress)
      disc = disc.merge(size: 1_048_576_000, start: 0.0) if disc[:folder]
      audio = %w[audio mixed].include?(disc[:kind])
      dir = Targets.directory(cfg, disc)
      if Targets.preview?(cfg, disc)
        flat = Targets.playlist_2d?(cfg, disc)
        profile = flat ? Video2D.profile(cfg, disc) : BD3D.profile(cfg)
        minutes = cfg[flat ? 'video2d_test_minutes' : 'bd3d_test_minutes']
        path = File.join(dir, disc[:label] + Output.suffix(cfg, disc))
        10.times do |i|
          raise Cancelled, 'Cancelled by operator' if cancel.call
          progress.call(path: path, bytes: i * 1_048_576, percent: i * 10,
                        phase: flat ? 'Encoding 2D test' : i < 3 ? 'Reading 3D test only' : 'Encoding 3D test')
          sleep 0.2
        end
        return { state: 'completed', path: path, bytes: 10_485_760,
                 message: "#{flat ? '2D' : '3D'} test only · #{minutes} min limit · #{profile}" }
      end
      mkv = Targets.mkv?(cfg, disc)
      path = dir + '\\' + disc[:label] + (audio || mkv ? '' : '.iso')
      speed = (audio ? 1.65 : disc[:kind].start_with?('bluray') ? 29.4 : 12.8) * 1_048_576
      bytes = disc[:start] * disc[:size]
      while bytes < disc[:size]
        raise Cancelled, 'Cancelled by operator' if cancel.call
        bytes = [bytes + speed * 0.5 * (0.95 + rand * 0.10), disc[:size]].min
        progress.call(path: path, bytes: bytes.to_i, percent: 100.0 * bytes / disc[:size],
                      phase: audio ? 'Reading audio' : mkv ? 'Saving MKV titles' : 'Imaging')
        sleep 0.5
      end
      { state: 'completed', path: path, bytes: disc[:size], message: 'Simulation completed' }
    end
  end
end
