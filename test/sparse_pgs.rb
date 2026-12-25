# frozen_string_literal: true

# Independent audio and synthetic PGS clear events. The middle subtitle
# track has no packets until near the end, like a sparse translation track.
module SparsePGS
  LANGUAGES = { 0x1100 => 'deu', 0x1101 => 'deu', 0x1102 => 'eng', 0x1103 => 'eng',
                0x1200 => 'deu', 0x1201 => 'eng', 0x1202 => 'eng' }.freeze

  def self.build(ffmpeg, file, seconds:, size:)
    args = [ffmpeg, '-nostdin', '-v', 'error', '-copyts', '-f', 'lavfi', '-i', "color=size=#{size}:rate=24",
            '-f', 'lavfi', '-i', "sine=sample_rate=48000:duration=#{seconds}"]
    late = seconds > 52 ? 51.67 : seconds - 0.5
    [0.918, late, 1.835].each_with_index do |time, i|
      path = File.join(File.dirname(file), "sub#{i}.sup")
      stamp = (time * 90_000).round
      header = 'PG' + [stamp, stamp].pack('NN')
      # Presentation composition segment with zero objects, followed by END.
      pcs = [1920, 1080, 0x10, 0, 0x80, 0, 0, 0].pack('nnCnC4')
      File.binwrite(path, header + [0x16, pcs.bytesize].pack('Cn') + pcs + header + [0x80, 0].pack('Cn'))
      args.concat(['-f', 'sup', '-i', path])
    end
    system(*args, '-map', '0:v', *(%w[-map 1:a] * 4), '-map', '2:s', '-map', '3:s', '-map', '4:s',
           '-t', seconds.to_s, '-c:v', 'libx264', '-preset', 'ultrafast', '-c:a', 'ac3', '-c:s', 'copy',
           '-max_interleave_delta', '0', '-f', 'mpegts', '-mpegts_m2ts_mode', '1', file, exception: true)
  end
end
