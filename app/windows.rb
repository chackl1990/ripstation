# frozen_string_literal: true

require 'ffi'
require 'digest'
require_relative 'media'
require_relative 'disc_folders'
require_relative 'file_listing'
require_relative 'windows_smb'

module RipStation
  # Only addresses drive letters reported as DRIVE_CDROM. No disk writes.
  class Windows
    extend FFI::Library
    ffi_lib 'kernel32'
    attach_function :oem_code_page, :GetOEMCP, [], :uint
    attach_function :drive_type, :GetDriveTypeW, [:pointer], :uint
    attach_function :dos_device, :QueryDosDeviceW, %i[pointer pointer uint], :uint, blocking: true
    attach_function :file_attributes, :GetFileAttributesW, [:pointer], :uint, blocking: true
    attach_function :open_device, :CreateFileW, %i[pointer uint uint pointer uint uint pointer], :intptr_t, blocking: true
    attach_function :close_device, :CloseHandle, [:intptr_t], :bool, blocking: true
    attach_function :control, :DeviceIoControl, %i[intptr_t uint pointer uint pointer uint pointer pointer], :int, blocking: true
    attach_function :volume, :GetVolumeInformationW, %i[pointer pointer uint pointer pointer pointer pointer uint], :bool, blocking: true

    attach_function :move_file, :MoveFileW, %i[pointer pointer], :int, blocking: true
    attach_function :set_error_mode, :SetErrorMode, [:uint], :uint
    attach_function :get_system_times, :GetSystemTimes, %i[pointer pointer pointer], :int
    attach_function :global_memory_status_ex, :GlobalMemoryStatusEx, [:pointer], :int

    def self.cpu_times
      # Three FILETIME values, in 100 ns units across logical processors.
      times = FFI::MemoryPointer.new(:uint64, 3)
      return if get_system_times(times, times + 8, times + 16).zero?
      times.read_array_of_uint64(3)
    end

    def self.physical_memory
      # MEMORYSTATUSEX starts with two DWORDs followed by total and
      # available physical memory in bytes (two 64-bit values).
      status = FFI::MemoryPointer.new(:char, 64)
      status.write_uint(status.size)
      return if global_memory_status_ex(status).zero?
      [status.get_uint64(8), status.get_uint64(16)]
    end

    module FileVersion
      extend FFI::Library
      ffi_lib 'version'
      attach_function :size, :GetFileVersionInfoSizeW, %i[pointer pointer], :uint
      attach_function :info, :GetFileVersionInfoW, %i[pointer uint uint pointer], :int
      attach_function :query, :VerQueryValueW, %i[pointer pointer pointer pointer], :int

      def self.read(path)
        name = FFI::MemoryPointer.from_string((path.tr('/', '\\') + "\0").encode('UTF-16LE').b)
        length = size(name, FFI::MemoryPointer.new(:uint))
        return unless length.between?(52, 4_194_304)
        data = FFI::MemoryPointer.new(:char, length)
        return if info(name, 0, length, data).zero?
        root = FFI::MemoryPointer.from_string("\\\0\0\0")
        pointer = FFI::MemoryPointer.new(:pointer)
        bytes = FFI::MemoryPointer.new(:uint)
        return if query(data, root, pointer, bytes).zero? || bytes.read_uint < 52
        # VS_FIXEDFILEINFO contains a language-independent four-part version.
        fixed = pointer.read_pointer
        return unless fixed.get_uint(0) == 0xfeef04bd
        parts = [fixed.get_uint(8), fixed.get_uint(12)].flat_map { |n| [n >> 16, n & 0xffff] }
        return if parts.all?(&:zero?)
        parts.pop if parts.last.zero?
        parts.join('.')
      end
    end

    module VirtualDisk
      extend FFI::Library
      ffi_lib 'virtdisk'
      attach_function :dependencies, :GetStorageDependencyInformation, %i[intptr_t uint uint pointer pointer], :uint, blocking: true
    end

    # Directory junctions and other reparse points can lead outside a destination.
    def self.plain_directory?(path)
      wide = FFI::MemoryPointer.from_string((path.tr('/', '\\') + "\0").encode('UTF-16LE').b)
      flags = file_attributes(wide)
      if flags == 0xffff_ffff
        error = FFI::LastError.winapi_error
        return false if [2, 3].include?(error)
        raise IsoImages::PathError.new(error, "Cannot check #{path} (Windows #{error})")
      end
      (flags & 0x410) == 0x10 # FILE_ATTRIBUTE_DIRECTORY without FILE_ATTRIBUTE_REPARSE_POINT
    end

    # MoveFileW never replaces a concurrently published file, including on SMB.
    def self.publish(source, target)
      paths = [source, target].map { |path| FFI::MemoryPointer.from_string((path.tr('/', '\\') + "\0").encode('UTF-16LE').b) }
      return unless move_file(*paths).zero?
      error = FFI::LastError.winapi_error
      # On SMB, a racing folder creation can also surface as access denied
      # or without a Win32 code. Only try another name if both paths exist.
      if [80, 183].include?(error) || ([0, 5].include?(error) && File.exist?(source) && File.exist?(target))
        raise Conflict, 'Target already exists'
      end
      reason = case error
               when 0 then 'Windows returned no error code'
               when 5 then 'Access denied (Windows 5)'
               when 32, 33 then "File or folder in use (Windows #{error})"
               when 53, 64, 67 then "Network share unavailable (Windows #{error})"
               when 206 then 'Path too long (Windows 206)'
               else "Windows #{error}"
               end
      raise Problem, "Cannot move to #{target.tr('/', '\\')} · #{reason}"
    end

    def initialize
      Windows.set_error_mode(1) # SEM_FAILCRITICALERRORS
      @drives = {}
      @unmounted = {}
      @counters = {}
      @video = {}
    end

    def available
      ('A'..'Z').select { |letter| optical?(letter) }
    end

    def mounted_drives
      available.select do |letter|
        device(letter) { |handle| drive_info(handle).last }
      rescue Problem
        false
      end
    end

    def browse_isos(path, offset)
      FileListing.browse(WindowsSmb, path, 'iso', '', offset)
    end

    def scan_isos(path, recursive, limit)
      DiscFolders.scan(path, recursive, limit, images_only: true).map { |entry| IsoImages.path(entry[:source]) }
    end

    def mount_iso(path)
      image = IsoImages.windows('mount', path: path)
      raise Problem, 'Windows did not return an optical drive' unless optical?(image.fetch(:letter))
      forget_image(image[:letter]) if image[:created]
      image
    end

    def iso_image(letter)
      IsoImages.windows('inspect', device: image_device(letter), letter: letter)
    end

    def unmount_iso(letter, path)
      result = IsoImages.windows('eject', device: image_device(letter), letter: letter, path: path)
      raise Problem, 'Windows did not confirm ISO ejection' unless result[:ok] == true
      forget_image(letter)
    end

    def drive_present?(letter)
      optical?(letter)
    end

    def probe(letter)
      unless optical?(letter)
        @video.delete(letter)
        @counters.delete(letter)
        @unmounted[letter] = true if @drives.delete(letter)&.last
        return ['Unmounted ISO', nil] if @unmounted[letter]
        raise Problem, 'Optical drive unavailable'
      end
      @unmounted.delete(letter)
      device(letter) do |handle|
        model, mounted = @drives[letter] ||= drive_info(handle)
        # IOCTL_STORAGE_CHECK_VERIFY2 returns the media change counter.
        change, error = ioctl(handle, 0x2d0800, 4)
        # A few drivers fail VERIFY2 without setting a Win32 error. Zero
        # means ERROR_SUCCESS, so try VERIFY and then the independent probes.
        change, error = ioctl(handle, 0x2d4800, 4) if error == 0
        if [21, 1112, 1167].include?(error)
          @video.delete(letter)
          @counters.delete(letter)
          return [model, nil]
        end
        raise DriveNotReady, "Drive not ready (Windows #{error})" if error && ![0, 1, 50].include?(error)

        # Let the monitor defer the first TOC and filesystem reads. Return
        # through device's ensure so no drive handle stays open while waiting.
        change = nil unless change&.bytesize == 4
        return [model, nil, change] if block_given? && !mounted && change && !yield(change)

        config, = ioctl(handle, 0x24058, 65_536, "\0" * 24)
        profile = config&.byteslice(6, 2)&.unpack1('n').to_i
        toc, = ioctl(handle, 0x24000, 804)
        types = track_types(toc)
        length, = ioctl(handle, 0x7405c, 8)
        size = length&.unpack1('Q<').to_i
        # Some optical drivers expose only IOCTL_CDROM_GET_DRIVE_GEOMETRY_EX.
        if size.zero? && !types.include?(:audio)
          geometry, = ioctl(handle, 0x24050, 512)
          size = geometry.byteslice(24, 8).unpack1('Q<') if geometry && geometry.size >= 32
        end
        if types.empty? && size.zero? && !change && !mounted
          @video.delete(letter)
          @counters.delete(letter)
          return [model, nil]
        end
        # Without a change counter, TOC or size is the first sign of media.
        # Defer the filesystem scan here. This token never authorizes a copy.
        if block_given? && !mounted && !change && !@counters.key?(letter)
          token = [size, toc]
          return [model, nil, token] unless yield(token)
        end
        # A cached counter keeps the dashboard stable, but must never
        # authorize a NAS continuation or automatic eject.
        uncertain = change.nil? && @counters.key?(letter)
        @counters[letter] = change if change
        change ||= @counters[letter]
        root = "#{letter}:\\"
        label, serial = volume_info(root)
        kind = if types.include?(:audio) && !types.include?(:data)
                 'audio'
               elsif (video = video_kind(letter, root, change, serial, size))
                 video
               elsif types.include?(:audio)
                 'mixed'
               elsif (0x40..0x43).cover?(profile)
                 'bluray'
               elsif (0x10..0x2f).cover?(profile)
                 'dvd'
               elsif (8..10).cover?(profile)
                 'cd'
               elsif size > 9_000_000_000
                 'bluray'
               elsif size > 900_000_000
                 'dvd'
               else
                 'cd'
               end
        audio = %w[audio mixed].include?(kind)
        size = 0 if audio
        # Mounted video ISOs can expose the file tree without raw geometry.
        # ISO imaging still requires a verified length in Task#iso.
        unless audio || (mounted && video) || (size.positive? && (size % 2048).zero?)
          raise DriveNotReady, 'Cannot read the exact disc length'
        end
        id = [change&.unpack1('V'), serial, size, toc&.unpack1('H*'), kind, label]
        if label.empty? || (types.include?(:audio) && label.casecmp?('Audio CD'))
          # Distinguish unlabeled discs even when Windows reports serial zero.
          fingerprint = Digest::SHA256.hexdigest([serial, size, toc].join(':'))[0, 10].upcase
          label = "Disc-#{fingerprint}"
        end
        [model, { letter: letter, mounted: mounted, label: label, kind: kind, size: size,
                  id: id, uncertain: uncertain, root: root, source: "\\\\.\\#{letter}:",
                  audio_toc: audio ? toc : nil }]
      end
    end

    def eject(letter)
      device(letter) do |handle|
        raise Problem, 'Unmount this ISO in Windows' if drive_info(handle).last
        _, error = ioctl(handle, 0x2d4808, 0)
        raise Problem, "Eject failed (Windows #{error})" if error
      end
    end

    # IOCTL_CDROM_SET_SPEED accepts two different structures (ntddcdrm.h).
    # A successful command does not prove that the firmware respects it.
    # Return nil for success or the Win32 error for the audio report.
    def audio_speed(letter, multiple, method = 'standard', restore: false)
      raise Problem, 'Invalid CD speed' unless multiple.is_a?(Integer) && AUDIO_SPEEDS.include?(multiple)
      rate = multiple.zero? ? 0xffff : (176.4 * multiple).round
      set_drive_rate(letter, rate, method, restore)
    end

    def bluray_speed(letter, limited)
      rate = limited ? 4500 : 0xffff
      errors = []
      %w[streaming standard].each do |method|
        error = set_drive_rate(letter, rate, method, !limited)
        return "#{method} accepted" unless error
        errors << "#{method} Windows #{error}"
      end
      errors.join(' · ')
    end

    private def set_drive_rate(letter, rate, method, restore)
      request = case method
                when 'standard'
                  [0, rate, 0xffff, 0].pack('VvvV')
                when 'streaming'
                  # CDROM_SET_STREAMING: kB per 1000 ms, whole medium,
                  # closest supported speed, no persistent change. Request
                  # optimal speed for pass 1 and restore defaults at cleanup.
                  [1, rate, 1000, 0xffff, 1000, 0, 0x7fff_ffff, 0,
                   restore ? 1 : 0, 0, 0, 0].pack('V8C4')
                else raise Problem, 'Unknown CD speed command'
                end
      device(letter) { |handle| ioctl(handle, 0x24060, 0, request).last }
    end

    # Displace cached sectors between extractions with a bounded CD-DA read
    # away from either end. Firmware controls the cache, so this is best effort.
    def refresh_audio_cache(letter, first, sectors)
      count = [sectors / 3, 2048].min
      return 'Disc too short for a cache read' if count < 16
      start = first + (sectors - count) / 2
      device(letter) do |handle|
        0.step(count - 1, 16) do |i|
          yield
          step = [count - i, 16].min
          # RAW_READ_INFO uses 2048-byte address units for all track modes.
          request = [(start + i) * 2048, step, 2].pack('Q<VV')
          data, error = ioctl(handle, 0x2403e, step * 2352, request)
          return 'Cache read unavailable' if error || data&.bytesize != step * 2352
        end
      end
      "Read #{count} other sectors"
    end

    private

    def image_device(letter)
      raise Problem, 'Optical drive unavailable' unless optical?(letter)
      buffer = FFI::MemoryPointer.new(:uint16, 1024)
      length = Windows.dos_device(wide("#{letter}:"), buffer, 1024)
      target = buffer.read_bytes(length * 2).force_encoding('UTF-16LE').encode('UTF-8').split("\0").first
      device = target.to_s[/\A\\Device\\(CdRom\d+)\z/i, 1]
      raise Problem, 'Windows could not identify the CD-ROM device' unless device
      "\\\\.\\#{device}"
    end

    def forget_image(letter)
      @drives.delete(letter)
      @video.delete(letter)
      @counters.delete(letter)
      @unmounted[letter] = true
    end

    def video_kind(letter, root, change, serial, size)
      # Avoid sending the optical head back to the index during a long
      # sequential copy. Only reuse a match with a media change counter.
      identity = [change, serial, size]
      cached = @video[letter]
      return cached.last if change&.bytesize == 4 && cached && cached.first == identity
      kind = Media.video_kind(root)
      @video[letter] = kind && [identity, kind]
      kind
    end

    def wide(string)
      FFI::MemoryPointer.from_string((string + "\0").encode('UTF-16LE').b)
    end

    def optical?(letter)
      letter.match?(/\A[A-Z]\z/) && Windows.drive_type(wide("#{letter}:\\")) == 5
    end

    def device(letter)
      raise Problem, 'Optical drive unavailable' unless optical?(letter)
      handle = Windows.open_device(wide("\\\\.\\#{letter}:"), 0x80000000, 3, nil, 3, 0, nil)
      raise DriveNotReady, "Drive access denied or unavailable (Windows #{FFI::LastError.winapi_error})" if handle == -1
      begin
        yield handle
      ensure
        Windows.close_device(handle)
      end
    end

    def ioctl(handle, code, size, request = nil)
      bytes = FFI::MemoryPointer.new(:uint)
      output = FFI::MemoryPointer.new(:char, size) if size.positive?
      input = FFI::MemoryPointer.from_string(request) if request
      ok = Windows.control(handle, code, input, request&.bytesize.to_i, output, size, bytes, nil)
      return [nil, FFI::LastError.winapi_error] if ok.zero?
      [output&.read_bytes(bytes.read_uint), nil]
    end

    def drive_info(handle)
      raw, = ioctl(handle, 0x2d1400, 1024, "\0" * 12)
      return ['Mounted ISO', true] if iso_dependency?(handle)
      return ['Optical drive', false] unless raw && raw.size >= 24
      names = raw.byteslice(12, 8).unpack('V2').filter_map do |offset|
        raw[offset..].split("\0").first&.strip if offset.positive? && offset < raw.size
      end
      model = names.empty? ? 'Optical drive' : names.join(' ').force_encoding('UTF-8').scrub
      bus = raw.unpack1('@28V') if raw.size >= 32
      virtual = [14, 15].include?(bus) || model.match?(/virtual (?:dvd|cd|bd)/i)
      [model, virtual]
    end

    def iso_dependency?(handle)
      # STORAGE_DEPENDENCY_INFO_VERSION_1, followed by TYPE_1 records.
      data = FFI::MemoryPointer.new(:char, 4096)
      data.write_uint(1)
      return false unless VirtualDisk.dependencies(handle, 0, data.size, data, nil).zero?
      count = data.get_uint(4)
      count <= (data.size - 8) / 28 && count.times.any? { |i| data.get_uint(16 + 28 * i) == 1 }
    end

    def volume_info(root)
      label = FFI::MemoryPointer.new(:char, 522)
      serial = FFI::MemoryPointer.new(:uint)
      ok = Windows.volume(wide(root), label, 261, serial, nil, nil, nil, 0)
      return ['', 0] unless ok
      [label.read_bytes(522).force_encoding('UTF-16LE').encode('UTF-8', invalid: :replace).delete("\0").strip, serial.read_uint]
    end

    def track_types(toc)
      return [] unless toc && toc.size >= 12
      count = toc.getbyte(3) - toc.getbyte(2) + 1
      return [] unless count.between?(1, 99) && toc.size >= 4 + 8 * count
      Array.new(count) { |i| (toc.getbyte(5 + i * 8) & 4).zero? ? :audio : :data }
    end
  end
end
