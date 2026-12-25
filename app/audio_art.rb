# frozen_string_literal: true

require_relative 'wave_tags'

module RipStation
  # MP3, FLAC, M4A and AIFF use FFmpeg's attached picture stream. Other
  # containers store the same JPEG in a binary tag instead of a video track.
  module AudioArt
    module_function

    def ogg_metadata(dir, jpeg)
      # Use a metadata file. An inline cover can exceed Windows' command length.
      picture = [3, 10].pack('N2') + 'image/jpeg' + [0, 0, 0, 0, 0, jpeg.bytesize].pack('N6') + jpeg
      path = File.join(dir, 'picture.ffmeta')
      File.binwrite(path, ";FFMETADATA1\nMETADATA_BLOCK_PICTURE=#{[picture].pack('m0')}\n")
      path
    end

    def wavpack(path, jpeg)
      image = "cover.jpg\0".b + jpeg
      item = [image.bytesize, 2].pack('V2') + "Cover Art (Front)\0".b + image
      # Extend the APEv2 tag written by FFmpeg. Its size excludes the header.
      File.open(path, 'r+b') do |file|
        file.seek(-32, IO::SEEK_END)
        footer = file.read(32)
        magic, version, size, count = footer.unpack('a8V3')
        start = file.size - size - 32
        raise Problem, 'Invalid WavPack tag' unless magic == 'APETAGEX' && version == 2000 && start.positive?
        file.seek(start)
        raise Problem, 'Missing WavPack tag header' unless file.read(12) == footer[0, 12]
        footer[12, 8] = [size + item.bytesize, count + 1].pack('V2')
        file.write(footer[12, 8])
        file.seek(-32, IO::SEEK_END)
        file.write(item, footer)
      end
    end

    # ASF Metadata Library supports pictures larger than 64 KiB. Only modify
    # the header of a newly encoded file, never an existing album.
    def wma(path, jpeg)
      name = "WM/Picture\0".encode('UTF-16LE').b
      image = [3, jpeg.bytesize].pack('CV') + "image/jpeg\0\0".encode('UTF-16LE').b + jpeg
      fields = [1, 0, 0, name.bytesize, 1, image.bytesize].pack('v5V') + name + image
      library = ['941c23449894d149a1411d134e457054', 24 + fields.bytesize].pack('H*Q<') + fields
      File.open(path, 'rb') do |file|
        header = file.read(30)
        size = header.unpack1('Q<', offset: 16)
        raise Problem, 'Invalid WMA header' unless size.between?(30, [file.size, 1_048_576].min)
        header << file.read(size - 30)
        objects = {}
        pos = 30
        while pos + 24 <= size
          guid, length = header.unpack('H32Q<', offset: pos)
          raise Problem, 'Invalid WMA object' unless length.between?(24, size - pos)
          objects[guid] = [pos, length]
          pos += length
        end
        props, plen = objects['a1dcab8c47a9cf118ee400c00c205365']
        ext, elen = objects['b503bf5f2ea9cf118ee300c00c205365']
        raise Problem, 'Missing WMA metadata header' unless props && plen >= 48 && ext && elen >= 46
        header[16, 8] = [size + library.bytesize].pack('Q<')
        header[props + 40, 8] = [file.size + library.bytesize].pack('Q<')
        header[ext + 16, 8] = [elen + library.bytesize].pack('Q<')
        header[ext + 42, 4] = [elen - 46 + library.bytesize].pack('V')
        header.insert(ext + elen, library)
        File.open(path + '.tagged', 'wbx') do |out|
          out.write(header)
          IO.copy_stream(file, out)
        end
      end
      File.rename(path + '.tagged', path)
    end
  end
end
