# frozen_string_literal: true

require_relative 'preview'
require_relative 'bd3d'
require_relative 'encoder_probe'
require_relative 'stereo_titles'

module RipStation
  # Verify and clean up each title independently before publishing the set.
  module Stereo
    class DestinationUnavailable < EncoderError; end
    TitleIssue = Struct.new(:message, :seconds, :incomplete) do
      def path(file)
        incomplete ? file.sub(/\.mkv\z/, '.incomplete.mkv') : file
      end
    end

    OUTPUT_INTERRUPTION_REASONS = [
      'No such file or directory', 'Input/output error', 'I/O error', 'Network is unreachable',
      'Network is down', 'Connection timed out', 'Connection reset by peer', 'No route to host'
    ].freeze

    def full_stereo
      mvc = @tools[:mvc]
      raise Problem, 'MVCSource missing. Check Tools & processes.' unless mvc && File.file?(mvc)
      target = File.join(@dir, Targets.clean(@disc[:label]))
      @progress.call(phase: 'Reading 3D playlists', path: target)
      excluded = []
      review = PlaylistReview.new(@cancel, @log)
      disc_index = BlurayIndex.new(@disc.fetch(:root), @cancel, review: review)
      plans = disc_index.full_plans(@cfg.fetch('min_minutes'), excluded: excluded, &@log)
      save_video_titles(plans, excluded, target, '3D', BD3D.profile(@cfg), tag: BD3D.suffix(@cfg), review: review) do |plan, file, report|
        process_stereo_title(plan, file, report)
      end
    end

    def save_video_titles(plans, excluded, target, kind, profile, tag: '', timing: nil, review: nil)
      failures = excluded.filter_map { |row| "#{row[:name]} · #{row[:error]}" if row[:error] }
      loops = excluded.size - failures.size
      if plans.empty? && failures.empty?
        return { state: 'completed', bytes: 0, path: nil, message: "Skipped all repeating playlists (#{loops}) · No output" }
      end
      titles = StereoTitles.new(plans, excluded, timing: timing, review: review)
      @progress.call(stereo_titles: titles)
      create_work_directory('Video')
      elapsed = 0
      issues = []
      missing_seconds = 0.0
      incomplete_count = 0
      bytes = verified = skipped = deselected = 0
      @packet_report = []
      plans.each_with_index do |plan, index|
        check!
        unless titles.claim(plan.title)
          @log.call("Skipped #{plan.title} · Deselected on dashboard")
          deselected += 1
          next
        end
        @log.call("#{kind} title #{index + 1} of #{plans.size} · #{plan.title} · #{profile} · " \
                  "#{video_time(plan.seconds)} · Chapters #{plan.chapters.size} · Segments #{plan.segments}")
        number = kind == 'MakeMKV' ? plan.id.to_i : index
        file = File.join(@partial, format('title_t%02d%s.mkv', number, tag))
        remaining = nil
        progress = 0
        last_seconds = nil
        report = lambda do |phase, fraction, size, rate = nil, **measurement|
          last_seconds = measurement[:position] if kind == '2D' && measurement[:position]
          work = titles.remaining
          if measurement[:timing] || !remaining.equal?(work)
            remaining = work
            later = work.except(:seconds)
            later[:encode_3d] += plan.frames if phase == 'Reading 3D'
            if measurement[:timing]
              measurement[:timing][:later] = later
            else
              measurement[:remaining_work] = later
            end
          end
          total = elapsed + plan.seconds + work[:seconds]
          progress = [fraction, progress].max
          ratio = (elapsed + plan.seconds * progress) / total
          @progress.call(phase: "#{phase} · #{index + 1}/#{plans.size}", percent: [ratio * 100, 99.9].min,
                         bytes: bytes + size, encoding_rate: rate, **measurement)
        end
        begin
          @active_titles = titles
          check!
          issue = yield plan, file, report
          bytes += File.size(issue.is_a?(TitleIssue) ? issue.path(file) : file)
          if issue.is_a?(TitleIssue)
            if issue.incomplete
              missing_seconds += plan.seconds - issue.seconds
              incomplete_count += 1
            end
            issues << issue.message
            @log.call(issue.message)
          else
            verified += 1
          end
        rescue Cancelled, Conflict
          raise
        rescue StandardError => e
          reason = e.message
          if last_seconds&.positive?
            reason = "#{reason} · Last #{profile.include?('MKVToolNix') ? 'mkvmerge' : 'FFmpeg'} progress #{video_time(last_seconds)} of #{video_time(plan.seconds)}"
          end
          if titles.interrupted(reason) == 'skipped'
            @log.call("Skipped #{plan.title} · Stopped on dashboard")
            skipped += 1
            next
          end
          check!
          failures << "#{plan.title} · #{reason}"
          @log.call("Failed #{failures.last}")
        ensure
          @active_titles = nil
        end
        elapsed += plan.seconds
      end
      check!
      unless @packet_report.empty?
        @job_log.write('Packet recovery report · Transport checks and FFmpeg discards may refer to the same fault')
        @packet_report.each { |line| @job_log.write(line) }
      end
      if verified.zero? && issues.empty?
        return { state: 'skipped', path: nil, bytes: 0, message: "All #{kind} titles skipped" } if failures.empty?
        reason = failures.one? ? "#{kind} title failed" : "All #{failures.size} attempted #{kind} titles failed"
        raise EncoderError, "#{reason} · #{failures.first}"
      end

      prefix = nil
      target = finish_output(@partial, target) do |title|
        prefix = title
        Output.name_titles(@partial, title, tag: tag)
        verify_video_folder(@partial)
      end
      summary = []
      summary << "#{verified} verified #{kind} #{verified == 1 ? 'title' : 'titles'}" if verified.positive?
      summary << "#{issues.size} saved with errors" if issues.any?
      summary << "#{incomplete_count} incomplete" if incomplete_count.positive?
      summary << "#{failures.size} failed" if failures.any?
      summary << "#{loops} #{loops == 1 ? 'loop' : 'loops'} skipped" if loops.positive?
      summary << "#{deselected} deselected" if deselected.positive?
      summary << "#{skipped} skipped while running" if skipped.positive?
      summary << profile
      summary << "See Job log · Packet recovery report" unless @packet_report.empty?
      summary << "First failure · #{failures.first}" if failures.any?
      summary.concat(issues.take(3))
      summary << 'See job log for all affected titles' if issues.size > 3 || failures.size > 1
      result = { state: 'completed', bytes: bytes, path: target, title_prefix: prefix, title_tag: tag,
                 stereo_warning: failures.any? || issues.any?, message: summary.join(' · ') }
      result[:video_errors] = true if issues.any?
      if missing_seconds.positive?
        result[:video_incomplete] = true
        result[:percent] = (100 * (elapsed - missing_seconds) / elapsed).clamp(0, 99.9)
      end
      result
    end

    def process_stereo_title(plan, file, report)
      Dir.mktmpdir('ripstation-sbs-') do |dir|
        FileUtils.copy_file(@tools[:mvc], File.join(dir, 'libavsmvc.dll'))
        read_title(dir, plan, report)
        encode_staged_title(dir, plan, file, report)
      end
    end

    # Only this attempt's unverified file may be removed, including on cancel.
    # A publish failure must never send a verified title through normal cleanup.
    def encode_staged_title(dir, plan, file, report, **options)
      with_title_file(file) { encode_title(dir, plan, file, report, **options) }
    end

    def with_title_file(file)
      check_stereo_target!(file)
      started = true
      @job_log&.start_encode
      issue = yield
      issue = nil unless issue.is_a?(TitleIssue)
      @active_titles&.check_skip!(verified: true, warning: issue&.message, incomplete: issue&.incomplete)
      if issue&.incomplete
        begin
          Output.move(file, issue.path(file))
        rescue SystemCallError, Problem => e
          raise Conflict, "Cannot label incomplete MKV at #{file} · #{e.message}"
        end
      end
      @verified_stereo = verified = true
      issue
    rescue Conflict
      # A conflicting file may have appeared while FFmpeg was probing inputs.
      # Neither cleanup below nor Task#cleanup_partial may remove it.
      started = false
      @partial = nil unless @verified_stereo
      raise
    ensure
      if started && !verified
        begin
          File.unlink(file)
        rescue Errno::ENOENT
          # The encoder may have failed before opening its output.
        rescue SystemCallError => e
          @log.call("Could not remove incomplete MKV #{file} · #{e.message}")
          raise Conflict, "Cannot remove incomplete MKV #{file}"
        end
      end
    end

    def check_stereo_target!(file)
      raise Conflict, "Output already exists at #{file}" if File.exist?(file) || File.symlink?(file)
    end

    # Reading both views can take minutes. Only restore this job's own
    # empty staging folder, never a share root or a folder with verified titles.
    def prepare_stereo_output(file)
      folder = File.dirname(file)
      if folder == @partial
        restore_stereo_folder(folder)
      elsif !File.stat(folder).directory?
        raise Conflict, "MKV destination is not a folder at #{folder}"
      end
      check_stereo_target!(file)
    rescue IsoImages::PathError => e
      raise unless [53, 64, 67, 121, 1231, 1232].include?(e.code)
      raise DestinationUnavailable, "MKV destination unavailable · #{e.message}"
    rescue Errno::ENOENT, Errno::EIO, Errno::ETIMEDOUT, Errno::ECONNRESET,
           Errno::ENETUNREACH, Errno::ENETDOWN, Errno::EHOSTUNREACH => e
      raise DestinationUnavailable, "MKV destination unavailable · #{e.message}"
    end

    def restore_stereo_folder(folder)
      plain = File.lstat(folder).directory?
      plain &&= Windows.plain_directory?(folder) if Gem.win_platform?
      raise Conflict, "MKV work folder changed at #{folder}" unless plain
    rescue Errno::ENOENT
      raise if @verified_stereo
      Dir.mkdir(folder)
      @log.call("Restored missing MKV work folder at #{folder}")
    end

    # Retry only an unavailable destination before the first write. Both
    # views, the stream layout and the generated scripts are still local.
    def with_stereo_output(file, profile: BD3D.profile(@cfg))
      attempts = 0
      begin
        check!
        interrupted = false
        prepare_stereo_output(file)
        describe = lambda do |text|
          reason = text[/^(?:\[[^\]\r\n]+\] *)*Error opening output #{Regexp.escape(file)}: ([^\r\n]+)/, 1]
          interrupted = OUTPUT_INTERRUPTION_REASONS.include?(reason)
          raise Conflict, "Output already exists at #{file}" if text.include?('already exists. Exiting.')
          BD3D.error_text(text)
        end
        yield describe
      rescue Cancelled, Conflict
        raise
      rescue Problem, SystemCallError => e
        interrupted ||= e.is_a?(DestinationUnavailable)
        if interrupted
          check_stereo_target!(file)
          limit = @automation.call.fetch('retries')
          if attempts < limit
            attempts += 1
            phase = "Retrying MKV output #{attempts} of #{limit}"
            @log.call("#{e.message} · #{phase} in #{Task::RETRY_SECONDS} seconds")
            @progress.call(phase: phase, encoding_rate: nil, eta: nil)
            wait_with_cancel(Task::RETRY_SECONDS)
            @job_log&.start_encode
            retry if attempts <= @automation.call.fetch('retries')
          end
        end
        raise EncoderError, "#{profile} · #{e.message}"
      end
    end

    def check_video_encoder(plan, report)
      check!
      report.call('Checking 3D encoder', 0, 0)
      EncoderProbe.check!(@tools.fetch(:ffmpeg), @cfg, size: plan.view_size, fps: plan.fps, job_log: @job_log) { check! }
    rescue EncoderError => e
      raise EncoderError, "#{BD3D.profile(@cfg)} · Encoder check failed · #{e.message}"
    end

    # Read each view once per play item. Only generated names are passed
    # to AviSynth and the concat demuxer. No disc or user text is executable.
    def read_title(dir, plan, report)
      check_video_encoder(plan, report) unless @cfg['bd3d_encoder'] == 'cpu'
      total = plan.bytes
      count = 0
      report.call('Reading 3D', 0, 0, timing: { kind: :read_3d, total: total, later: { encode_3d: plan.frames } }, position: 0)
      plan.pairs.each_with_index do |pair, i|
        File.open(File.join(dir, "#{i}.m2ts"), 'wb') do |mux|
          pair.zip(%w[264 mvc]).each_with_index do |(clip, ext), eye|
            File.open(File.join(dir, "#{i}.#{ext}"), 'wb') do |out|
              read_clip(clip, out, eye.zero? ? mux : nil) do |amount|
                count += amount
                report.call('Reading 3D', 0.3 * count / total, count, position: count)
              end
            end
          end
        end
      end
    end

    def stereo_scripts(dir, plan)
      num, den = plan.fps
      clock = BlurayIndex::CLOCK
      frames_per_tick = Rational(num, den * clock)
      ticks = frames_so_far = 0
      script = +"LoadPlugin(ScriptDir() + \"/libavsmvc.dll\")\n"
      manifest = +"ffconcat version 1.0\n"
      names = plan.timeline.map.with_index do |(start, finish, first), i|
        # Round the cumulative duration so rounding at many joins cannot
        # move the picture away from the original audio and chapter clock.
        ticks += finish - start
        frames = (ticks * frames_per_tick).round - frames_so_far
        frames_so_far += frames
        skip = ([0, start - first].max * frames_per_tick).round
        raise Problem, 'Empty 3D play item' unless frames.positive?
        script << "v#{i} = MVCSource(ScriptDir() + \"/#{i}.264\", dependent=ScriptDir() + \"/#{i}.mvc\", " \
                  "stack=\"sbs\", swaplr=#{plan.swap}, fpsnum=#{num}, fpsden=#{den}, threads=-1, showprogress=false)" \
                  ".Trim(#{skip}, -#{frames})\n"
        manifest << "file #{i}.m2ts\n"
        manifest << "inpoint #{start.fdiv(clock)}\noutpoint #{finish.fdiv(clock)}\n"
        manifest << "duration #{(finish - start).fdiv(clock)}\n"
        "v#{i}"
      end
      File.write(File.join(dir, 'stereo.avs'), script + names.join(" ++ \\\n") + "\n")
      File.write(File.join(dir, 'tracks.ffconcat'), manifest)
      marks = plan.chapters + [(plan.seconds * clock).round]
      chapters = +";FFMETADATA1\n"
      marks.each_cons(2).with_index do |(start, finish), i|
        chapters << "[CHAPTER]\nTIMEBASE=1/#{clock}\nSTART=#{start}\nEND=#{finish}\ntitle=Chapter #{i + 1}\n"
      end
      File.write(File.join(dir, 'chapters.txt'), chapters)
    end

    def stereo_info(dir, path)
      entries = 'stream=index,codec_type,codec_name,width,height,id,start_time,bits_per_raw_sample,sample_fmt:' \
                'stream_tags=stereo_mode,language,DURATION:' \
                'chapter=start_time,end_time:format=duration'
      args = [@tools.fetch(:ffprobe), '-v', 'error', '-show_entries', entries, '-of', 'json', path]
      JSON.parse(execute(args, dir, quiet: true, capture: 2_097_152) { |text| text.bytesize })
    rescue JSON::ParserError
      raise Problem, 'Cannot read 3D stream information'
    end

    def source_layout(dir, plan)
      layouts = plan.timeline.each_index.map do |i|
        streams = stereo_info(dir, "#{i}.m2ts").fetch('streams')
        base = streams.find { |s| s['codec_name'] == 'h264' && s['id'].to_i(16) == 0x1011 }
        raise Problem, 'Missing AVC base view' unless base && base['width'].to_i.positive?
        tracks = streams.filter_map do |s|
          next unless s['codec_type'] == 'audio' || s['codec_name'] == 'hdmv_pgs_subtitle'
          pid = s.fetch('id').to_i(16)
          lang = plan.languages[pid] || s.dig('tags', 'language') || 'und'
          codec = s.fetch('codec_name')
          # Matroska stores LPCM as native PCM. This is a lossless repack.
          if codec == 'pcm_bluray'
            codec = s['bits_per_raw_sample'].to_i > 16 || s['sample_fmt'] == 's32' ? 'pcm_s24le' : 'pcm_s16le'
          end
          { pid: pid, index: s.fetch('index'), type: s.fetch('codec_type'), codec: codec, language: lang }
        end
        missing = plan.languages.keys - tracks.map { |t| t[:pid] }
        raise Problem, 'Audio or PGS track missing from 3D source' unless missing.empty?
        [base.fetch('width'), base.fetch('height'), tracks]
      end
      raise Problem, '3D clips have incompatible stream layouts' unless layouts.uniq.one?
      layouts.first
    end

    # Inspect the saved MKV, never the source disc. Packet flags measure
    # seekable keyframes, not visual quality or player compatibility.
    def check_qsv_keyframes(dir, file)
      args = [@tools.fetch(:ffprobe), '-v', 'error', '-select_streams', 'v:0', '-read_intervals', '%+12',
              '-show_entries', 'packet=pts_time,flags', '-of', 'json', file]
      packets = JSON.parse(execute(args, dir, quiet: true, capture: 262_144) { |s| s.bytesize }).fetch('packets')
      stamps = packets.map { |packet| Float(packet.fetch('pts_time')) }
      keys = packets.zip(stamps).filter_map { |packet, stamp| stamp if packet.fetch('flags').include?('K') }
      raise EncoderError, 'Intel QSV · Missing initial HEVC keyframe' if keys.empty? || keys.first > 0.25
      gap = (keys + [stamps.max]).each_cons(2).map { |a, b| b - a }.max
      if gap > 2.25
        raise EncoderError, "Intel QSV · HEVC keyframe gap #{gap.round(3)} s exceeds the 2 s compatibility target"
      end
      @log.call("Intel QSV · #{keys.size} keyframes checked at video start · Longest gap #{gap.round(3)} s")
    rescue JSON::ParserError, KeyError, TypeError, ArgumentError
      raise EncoderError, 'Intel QSV · Cannot verify HEVC keyframe spacing'
    end

    # Inspect the physical packet order, not just track start times. A file
    # can have correct PTS and keyframes but start with seconds of audio
    # before the player sees the corresponding video packets.
    def check_stereo_start(dir, file, tracks)
      audio = tracks.each_index.filter_map { |i| i + 1 if tracks[i][:type] == 'audio' }
      return if audio.empty?

      args = [@tools.fetch(:ffprobe), '-v', 'error', '-read_intervals', '%+4',
              '-show_entries', 'packet=stream_index,pts_time', '-of', 'csv=p=0', file]
      packets = execute(args, dir, quiet: true, capture: 2_097_152) { |s| s.bytesize }
      video = nil
      lead = 0.0
      packets.each_line do |line|
        next unless (match = line.match(/\A(\d+),(-?\d+(?:\.\d+)?)(?:,|\s|\z)/))
        index, time = match[1].to_i, match[2].to_f
        if index.zero?
          # B-frames can arrive out of presentation order.
          video = [time, video || time].max
        elsif audio.include?(index)
          lead = [lead, time - (video || 0.0)].max
        end
      end
      if lead > 1.0
        raise EncoderError, format('Invalid MKV packet order · Audio written %.3f s ahead of video at startup', lead)
      end
      raise EncoderError, 'No video packets at the start of the MKV' unless video
      @log.call(format('MKV packet order verified at startup · Maximum audio lead %.3f s', lead))
    end

    def encode_title(dir, plan, file, report, limit: nil)
      stereo_scripts(dir, plan)
      width, height, tracks = source_layout(dir, plan)
      half = @cfg['sbs'] == 'half'
      hevc = @cfg['bd3d_codec'] == 'h265'
      # Looking for a late or absent PGS cue can pull every audio stream
      # tens of seconds ahead of AviSynth. Give PGS its own reader on the
      # same bounded local files. Keep FFmpeg's finite interleave buffer.
      separate_pgs = tracks.any? { |t| t[:type] == 'audio' } && tracks.any? { |t| t[:type] == 'subtitle' }
      manifest = %w[-f concat -safe 1 -i tracks.ffconcat]
      args = [@tools.fetch(:ffmpeg), '-nostdin', '-v', 'error', '-xerror', '-n', '-progress', 'pipe:1',
              *BD3D.device_args(@cfg), '-f', 'avisynth', '-i', 'stereo.avs', *manifest,
              '-f', 'ffmetadata', '-i', 'chapters.txt']
      if separate_pgs
        args.concat(manifest)
        @log.call('Reading audio and PGS separately from the same local 3D clips')
      end
      args.concat(%w[-map 0:v:0 -map_chapters 2 -c:a copy -c:s copy -disposition:s 0])
      tracks.each_with_index do |track, i|
        input = separate_pgs && track[:type] == 'subtitle' ? 3 : 1
        args.concat(['-map', "#{input}:#{track[:index]}", "-metadata:s:#{i + 1}", "language=#{track[:language]}"])
        args.concat(["-c:#{i + 1}", track[:codec]]) if %w[pcm_s16le pcm_s24le].include?(track[:codec])
      end
      # This output cap is independent of the per-eye read limits.
      args.concat(['-t', limit.to_s]) if limit
      args.concat(['-vf', half ? 'scale=iw/2:ih:flags=lanczos,setsar=1' : 'setsar=1',
                   *BD3D.video_args(@cfg, fps: plan.fps), '-metadata:s:v:0', 'stereo_mode=left_right',
                   '-f', 'matroska', file])
      frame_rate = plan.fps.first.fdiv(plan.fps.last)
      with_stereo_output(file) do |describe|
        report.call('Encoding 3D', 0.30, 0, timing: { kind: :encode_3d, total: plan.frames }, position: 0)
        execute(args, dir, quiet: true, error_text: describe, stereo: true) do |tail|
          # out_time can follow a copied subtitle far ahead of the encoder.
          frames = tail.scan(/^frame=\s*(\d+)/).last&.first.to_i
          seconds = frames / frame_rate
          fps = tail.scan(/^fps=\s*([\d.]+)/).last&.first.to_f
          speed = fps / frame_rate
          rate = format('%.1f fps · %.2f×', fps, speed) if fps.positive? && speed.positive?
          bytes = File.size?(file).to_i
          report.call('Encoding 3D', 0.30 + 0.69 * [seconds / plan.seconds, 1].min, bytes, rate, position: frames)
          [seconds, bytes, tail.bytesize]
        end
      end
      report.call('Verifying 3D', 0.99, File.size(file))
      raise EncoderError, 'FFmpeg reported a backward MKV timestamp jump' if @job_log&.timestamp_jump
      check_stereo_start(dir, file, tracks)
      check_qsv_keyframes(dir, file) if BD3D.qsv_compat?(@cfg)
      info = stereo_info(dir, file)
      video, *saved = info.fetch('streams')
      if limit && info.dig('format', 'duration').to_f > limit
        raise Problem, '3D test exceeds the selected duration'
      end
      # The container duration may be correct even if one view ran out early.
      stamp = video&.dig('tags', 'DURATION')
      duration = stamp&.split(':')&.reduce(0.0) { |time, part| 60 * time + part.to_f }
      unless video && duration && (duration - plan.seconds).abs <= 0.15 && video['codec_name'] == (hevc ? 'hevc' : 'h264') &&
             video['width'] == width * (half ? 1 : 2) && video['height'] == height &&
             video.dig('tags', 'stereo_mode') == 'left_right' &&
             (info.dig('format', 'duration').to_f - plan.seconds).abs <= 1
        raise Problem, '3D video duration, layout or codec verification failed'
      end
      unless saved.size == tracks.size && tracks.zip(saved).all? { |track, stream|
        stream['codec_name'] == track[:codec] && (stream.dig('tags', 'language') || 'und') == track[:language]
      }
        raise Problem, '3D audio or PGS verification failed'
      end
      chapters = info.fetch('chapters', [])
      unless chapters.size == plan.chapters.size && chapters.zip(plan.chapters).all? { |ch, tick|
        (ch.fetch('start_time').to_f - tick.fdiv(BlurayIndex::CLOCK)).abs < 0.05
      }
        raise Problem, '3D chapter verification failed'
      end
      @log.call("Verified #{plan.title} · #{saved.count { |s| s['codec_type'] == 'audio' }} audio · " \
                "#{saved.count { |s| s['codec_name'] == 'hdmv_pgs_subtitle' }} PGS · #{chapters.size} " \
                "#{chapters.one? ? 'chapter' : 'chapters'}")
    end
  end
end
