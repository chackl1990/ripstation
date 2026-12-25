# frozen_string_literal: true

require 'tmpdir'
require_relative 'bluray_index'

module RipStation
  # Only the bounded reader sees the original streams.
  module Preview
    def preview
      mvc = @tools[:mvc]
      raise Problem, 'MVCSource missing. Run install\\update.bat on this PC.' unless mvc && File.file?(mvc)
      suffix = Output.suffix(@cfg, @disc)
      target = File.join(@dir, Targets.clean(@disc[:label]) + suffix)
      raise Conflict, 'Test MKV already exists. Move or rename it first.' if !@disc[:batch_id] && File.exist?(target)
      @partial = "#{target}.#{SecureRandom.hex(6)}.partial"
      @progress.call(phase: 'Checking 3D time index', path: target)
      minutes = @cfg.fetch('bd3d_test_minutes')
      plan = BlurayIndex.new(@disc.fetch(:root), @cancel).plan(minutes, &@log)
      @log.call("3D test only · #{plan.title} · #{plan.seconds.round(2)} s · #{BD3D.profile(@cfg)}")
      Dir.mktmpdir('ripstation-test-') do |dir|
        FileUtils.copy_file(mvc, File.join(dir, 'libavsmvc.dll'))
        percent = 0
        report = lambda do |phase, fraction, size, rate = nil, **measurement|
          percent = [percent, fraction * 100].max
          @progress.call(phase: "#{phase} test · #{minutes} min limit", bytes: size, percent: percent,
                         encoding_rate: rate, **measurement)
        end
        read_title(dir, plan, report)
        encode_staged_title(dir, plan, @partial, report, limit: 60 * minutes)
      end
      check!
      bytes = File.size(@partial)
      name = @final_name&.call
      if name || @disc[:batch_id]
        target = Output.move_free(@partial, name ? Output.with_name(target, name) : target, suffix)
      else
        publish(@partial, target)
      end
      { state: 'completed', path: target, bytes: bytes, message: "3D test only · #{minutes} min limit · #{BD3D.profile(@cfg)}" }
    end

    # Read each 192-byte M2TS packet once within its CLPI cap. Extract the
    # AVC/MVC elementary stream without asking a demuxer to seek on the disc.
    def read_clip(clip, out, audio)
      left = clip.bytes
      started = false
      File.open(clip.path, 'rb') do |source|
        while left.positive?
          check!
          amount = [left, 4096 * BlurayIndex::PACKET].min
          block = source.sysread(amount)
          raise Problem, 'Incomplete 3D input' unless block.bytesize == amount
          video = String.new(capacity: amount, encoding: Encoding::BINARY)
          4.step(amount - 1, BlurayIndex::PACKET) do |pos|
            raise Problem, 'Invalid M2TS sync byte' unless block.getbyte(pos) == 0x47
            flags = block.getbyte(pos + 1)
            next unless ((flags & 31) << 8 | block.getbyte(pos + 2)) == clip.pid
            ctrl = block.getbyte(pos + 3)
            raise Problem, 'Unreadable 3D video packet' if flags.anybits?(128) || ctrl.anybits?(0xc0)
            next unless ctrl.anybits?(16)
            start = pos + 4
            finish = pos + 188
            start += 1 + block.getbyte(start) if ctrl.anybits?(32)
            if flags.anybits?(64)
              unless start + 9 <= finish && block.byteslice(start, 3) == "\x00\x00\x01".b
                raise Problem, 'Invalid 3D PES header'
              end
              start += 9 + block.getbyte(start + 8)
              started = true
            end
            raise Problem, 'Invalid 3D payload length' if start > finish
            video << block.byteslice(start, finish - start) if started
          end
          out.write(video)
          audio&.write(block)
          yield amount
          left -= amount
        end
      end
      raise Problem, 'Missing 3D video track' unless started
    end

    def probe_test(dir, file, format)
      args = [@tools.fetch(:ffprobe), '-v', 'quiet', '-select_streams', 'v:0', '-show_entries',
              'stream=codec_name,width,height,avg_frame_rate:stream_tags=stereo_mode:format=duration', '-of', 'json',
              '-f', format, file]
      JSON.parse(execute(args, dir, quiet: true) { |tail| tail.bytesize })
    end
  end
end
