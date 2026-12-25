# frozen_string_literal: true

module RipStation
  # Read only the disc structure. A volume name or the capacity cannot
  # distinguish 2D, stereo and UHD editions of the same movie.
  module Media
    module_function

    def video_kind(root)
      bdmv = File.join(root, 'BDMV')
      return bluray_kind(bdmv) if File.directory?(bdmv)
      return 'dvd_video' if File.directory?(File.join(root, 'VIDEO_TS'))
      return 'vcd' unless vcd_tracks(root).empty?
    end

    def bluray_kind(bdmv)
      index = index_info(File.join(bdmv, 'index.bdmv')) ||
              index_info(File.join(bdmv, 'BACKUP', 'index.bdmv'))
      # AppInfoBDMV starts at byte 40 with a 32-bit length. The 3D content
      # flag is separate from the initial output mode preference (0x40).
      return 'bluray_3d' if index && (index.getbyte(44) & 0x20).positive?
      return 'bluray_uhd' if index&.start_with?('INDX0300')
      ssif = File.join(bdmv, 'STREAM', 'SSIF')
      if File.directory?(ssif)
        Dir.each_child(ssif) do |name|
          next unless name.match?(/\A\d{5}\.ssif\z/i)
          file = File.join(ssif, name)
          return 'bluray_3d' if File.file?(file) && File.size?(file)
        end
      end
      'bluray_video'
    end

    def index_info(path)
      data = File.binread(path, 78)
      return unless data&.bytesize == 78 && data.match?(/\AINDX(?:0100|0200|0240|0300)/)
      data if data.unpack1('@40N') == 34
    rescue SystemCallError
      nil
    end

    def vcd_tracks(root)
      { 'MPEGAV' => /\AAVSEQ\d+\.dat\z/i, 'MPEG2' => /\AAVSEQ\d+\.mpg\z/i }.flat_map do |folder, pattern|
        dir = File.join(root, folder)
        next [] unless File.directory?(dir)
        Dir.children(dir).grep(pattern).sort.map { |name| File.join(dir, name) }.select { |file| File.file?(file) }
      end
    end
  end
end
