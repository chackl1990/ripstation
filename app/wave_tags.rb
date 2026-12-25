# frozen_string_literal: true

module RipStation
  # FFmpeg's WAV muxer cannot write a front cover. Append an ID3v2.3
  # RIFF chunk, leaving the original PCM and its length untouched.
  module WaveTags
    FRAMES = { title: 'TIT2', artist: 'TPE1', album: 'TALB', album_artist: 'TPE2',
               track: 'TRCK', disc: 'TPOS', genre: 'TCON', date: 'TYER', publisher: 'TPUB', isrc: 'TSRC' }.freeze
    module_function

    def frame(id, data)
      [id, data.bytesize, 0].pack('a4Nn') + data
    end

    def unicode(value)
      "\xff\xfe".b + value.to_s.encode('UTF-16LE').b
    end

    def write(path, tags, jpeg)
      frames = ''.b
      tags.each do |name, value|
        if (id = FRAMES[name])
          frames << frame(id, "\x01".b + unicode(name == :date ? value[0, 4] : value))
        else
          frames << frame('TXXX', "\x01".b + unicode(name) + "\0\0".b + unicode(value))
        end
      end
      frames << frame('APIC', "\0image/jpeg\0\x03\0".b + jpeg) if jpeg
      length = [21, 14, 7, 0].map { |shift| (frames.bytesize >> shift) & 127 }.pack('C*')
      id3 = "ID3\x03\0\0".b + length + frames
      File.open(path, 'r+b') do |out|
        out.seek(0, IO::SEEK_END)
        out.write(['id3 ', id3.bytesize].pack('a4V'), id3)
        out.write("\0") if id3.bytesize.odd?
        size = out.pos - 8
        out.seek(4)
        out.write([size].pack('V'))
      end
    end
  end
end
