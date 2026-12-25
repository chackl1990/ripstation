# frozen_string_literal: true

require_relative 'disc_titles'
require_relative 'video_color'
require_relative 'video_reader'
require_relative 'dolby_vision'

module RipStation
  # Read titles in place and stage MKVs directly in the destination.
  module FFmpegVideo
    include DolbyVision

    # FFmpeg takes microseconds. Never request an unlimited packet queue.
    INTERLEAVE_US = '120000000'

    def ffmpeg_video
      @job_log ||= JobLog.new
      test = Targets.preview?(@cfg, @disc)
      @video_profile = Video2D.encoder(@cfg) if Targets.encode_2d?(@cfg, @disc)
      @video_label = Video2D.profile(@cfg, @disc)
      @video_timing = @video_profile ? :encode_2d : :copy_2d
      target = File.join(@dir, Targets.clean(@disc[:label]) + Output.suffix(@cfg, @disc))
      @progress.call(phase: 'Reading video titles', path: target)
      excluded = []
      review = PlaylistReview.new(@cancel, @log) unless test || @disc[:kind] == 'dvd_video'
      index = DiscTitles.new(@disc, @cancel, review: review)
      plans = index.plans(test ? 0 : @cfg.fetch('min_minutes'), excluded, &@log)
      if test
        plan = plans.max_by(&:seconds)
        raise EncoderError, "No supported 2D test title · #{excluded.first&.dig(:error) || 'Repeating titles'}" unless plan
        return video_test(plan, target)
      end
      save_video_titles(plans, excluded, target, '2D', @video_label, timing: @video_timing, review: review) do |plan, file, report|
        save_2d_title(plan, file, report)
      end
    end

    def video_test(plan, target)
      minutes = @cfg.fetch('video2d_test_minutes')
      @log.call("2D test only · #{plan.title} · #{minutes} min limit · #{@video_label}")
      @partial = "#{target}.#{SecureRandom.hex(6)}.partial"
      report = lambda do |phase, fraction, size, rate = nil, **measurement|
        @progress.call(phase: "#{phase} test · #{minutes} min limit", bytes: size, percent: fraction * 100,
                       encoding_rate: rate, **measurement)
      end
      save_2d_title(plan, @partial, report, limit: 60 * minutes)
      bytes = File.size(@partial)
      path = finish_output(@partial, target)
      { state: 'completed', path: path, bytes: bytes, message: "2D test only · #{minutes} min limit · #{@video_label}" }
    end

    # libdvdnav and libbluray can write native diagnostics to stderr even
    # at quiet log levels. Keep their messages out of the JSON stream.
    def video_info(dir, input, frames: nil)
      name = File.join(dir, "#{SecureRandom.hex(6)}.json")
      args = [@tools.fetch(:ffprobe), '-v', 'error', '-of', 'json', '-o', name]
      if frames
        args.concat(['-select_streams', frames.to_s, '-read_intervals', '%+#16', '-show_frames'])
      else
        args.concat(%w[-show_streams -show_chapters -show_format])
      end
      execute(args + input, dir, quiet: true) { |s| s.bytesize }
      raise Problem, 'Invalid video probe report size' unless File.size(name).between?(2, 8_388_608)
      JSON.parse(File.binread(name))
    rescue JSON::ParserError
      raise Problem, 'Cannot read FFprobe video report'
    end

    def video_chapters(dir, plan, duration)
      marks = plan.chapters.take_while { |sec| sec < duration }
      data = +";FFMETADATA1\n"
      (marks + [duration]).each_cons(2).with_index do |(start, finish), i|
        data << "[CHAPTER]\nTIMEBASE=1/90000\nSTART=#{(start * 90_000).round}\nEND=#{(finish * 90_000).round}\ntitle=Chapter #{i + 1}\n"
      end
      File.write(File.join(dir, 'chapters.txt'), data)
      marks
    end

    VideoLayout = Struct.new(:primary, :tracks, :secondary, :layer, :expected, :bytes)

    def missing_tracks(plan, streams)
      found = streams.filter_map { |s| s['id'].to_s.to_i(16) if %w[audio subtitle].include?(s['codec_type']) }
      plan.languages.keys - found
    end

    def video_error_stage(reason, stage)
      case reason
      when /unrecoverable read|medium error|cyclic redundancy|unrecovered read/i then 'Disc read error'
      when /unable decrypt|bus encryption|AACS.*failed/i then 'Source access (content protection)'
      when /no space left|disk full|writing.*failed|output file.*open/i then 'Destination write'
      when /access denied|permission denied|cannot open.*input/i then 'File access'
      else stage
      end
    end

    def probe_video_layout(dir, plan)
      info = video_info(dir, plan.input)
      streams = info.fetch('streams')
      missing = missing_tracks(plan, streams)
      if missing.any?
        # A short lead-in can consume the whole default probe. Use the same
        # scan limits for FFmpeg so its stream indices match the second probe.
        ids = missing.map { |pid| format('0x%04x', pid) }.join(', ')
        @log.call("#{plan.title} · Missing PIDs #{ids} · Scanning up to 30 s or 128 MiB")
        plan.input = %w[-analyzeduration 30000000 -probesize 134217728] + plan.input
        info = video_info(dir, plan.input)
        streams = info.fetch('streams')
      end
      video_streams(plan, streams).tap { |layout| layout.bytes = info.dig('format', 'size').to_i }
    rescue Cancelled, Conflict
      raise
    rescue Problem => e
      raise Problem, "#{video_error_stage(e.message, 'FFprobe input analysis')} · #{e.message}"
    end

    def video_streams(plan, streams)
      videos = streams.select { |s| s['codec_type'] == 'video' && s.dig('disposition', 'attached_pic') != 1 }
      video = videos.find { |s| s['id'].to_s.to_i(16) == 0x1011 } || videos.first
      raise Problem, 'Missing video stream' unless video && video['width'].to_i.positive?
      if @disc[:kind] == 'bluray_uhd'
        enhancement = streams.find { |s| s['id'].to_s.to_i(16) == 0x1015 }
        if enhancement && (!videos.include?(enhancement) || video['id'].to_s.to_i(16) != 0x1011)
          raise Problem, 'Cannot identify both UHD video layers at PIDs 0x1011 and 0x1015'
        end
      end
      secondary, layer = extra_video(plan, video, videos - [video])
      if plan.start && (video['start_time'].to_f - plan.start).abs > 0.1
        raise Problem, 'Short Blu-ray clip starts outside the playlist cut'
      end
      tracks = streams.select { |s| %w[audio subtitle].include?(s['codec_type']) }
      missing = missing_tracks(plan, tracks)
      if missing.any?
        details = missing.map { |pid| format('0x%04x (%s)', pid, plan.languages[pid]) }
        raise Problem, "Audio or subtitle stream missing from playlist · #{details.join(', ')}"
      end
      VideoLayout.new(video, tracks, secondary, layer, video_tracks(tracks, plan.languages))
    end

    def extra_video(plan, video, others)
      return [[], nil] if others.empty?
      details = [video, *others].map { |s| "#{s['id']} #{s['codec_name']} #{s['width']}x#{s['height']}" }.join(' · ')
      @log.call("#{plan.title} · Video streams · #{details}")
      if @disc[:kind] == 'bluray_3d' && others.all? { |s| s['id'].to_s.to_i(16) == 0x1012 && s['codec_name'] == 'h264' }
        return [[], nil] # Existing 2D base-view extraction from MVC.
      end
      unless @disc[:kind] == 'bluray_uhd' && video['id'].to_s.to_i(16) == 0x1011
        raise Problem, "Unsupported extra video streams · #{details}"
      end
      unless %w[ffmpeg_copy mkvmerge].include?(@cfg.dig('video_formats', @disc[:kind]))
        raise Problem, 'Extra UHD video streams require FFmpeg (Lossless)'
      end
      secondary, layers = others.partition do |s|
        s['id'].to_s.to_i(16).between?(0x1b00, 0x1b1f) && s['codec_name'] == 'h264' && s['width'].to_i.positive?
      end
      return [secondary, nil] if layers.empty?

      # The PID only identifies a candidate. mkvmerge must confirm pairing.
      layer = layers.first
      unless layers.one? && [video, layer].all? { |s| s['codec_name'] == 'hevc' } &&
             [0x1012, 0x1015].include?(layer['id'].to_s.to_i(16))
        raise Problem, "Unrecognized UHD video layout · #{details}"
      end
      [secondary, layer]
    end

    def video_tracks(tracks, languages)
      tracks.map do |s|
        codec = s.fetch('codec_name')
        lang = languages[s['id'].to_s.to_i(16)] || s.dig('tags', 'language') || 'und'
        # Disc LPCM has a packet header which Matroska cannot store directly.
        if %w[pcm_bluray pcm_dvd].include?(codec)
          codec = s['bits_per_raw_sample'].to_i > 16 || s['sample_fmt'] == 's32' ? 'pcm_s24le' : 'pcm_s16le'
        end
        [s['codec_type'], codec, lang, s['channels']]
      end
    end

    def video_rate(video)
      %w[avg_frame_rate r_frame_rate].each do |key|
        rate = video[key].to_s.split('/').map(&:to_i)
        return rate if rate.size == 2 && rate.all?(&:positive?)
      end
      raise Problem, 'Video frame rate is unavailable'
    end

    def video_reader(plan, layout)
      return unless @disc[:kind].start_with?('bluray_') && layout.bytes.to_i.positive?
      retries = -> { @automation.call.fetch('retries') }
      return if retries.call.zero?
      input = plan.input.drop_while { |arg| !%w[-playlist -i].include?(arg) }
      if !@disc[:mounted] && !@disc[:folder] && @audio_drive.respond_to?(:bluray_speed)
        speed = ->(limited) { @audio_drive.bluray_speed(@disc.fetch(:letter), limited) }
      end
      pids = [layout.primary, *layout.tracks, *layout.secondary].map { |s| s['id'].to_s.to_i(16) }.reject(&:zero?)
      VideoReader.new(@tools.fetch(:ffmpeg), input, layout.bytes, @log, @job_log, retries, @same_disc,
                      pids: pids.uniq, speed: speed)
    end

    def save_2d_title(plan, file, report, limit: nil)
      check!
      report.call('Checking 2D streams', 0, 0)
      Dir.mktmpdir('ripstation-video-') do |dir|
        if @cfg.dig('video_formats', @disc[:kind]) == 'mkvmerge'
          return with_title_file(file) { direct_playlist(dir, plan, file, report) }
        end
        layout = probe_video_layout(dir, plan)
        video = layout.primary
        # Leave space for the last copied audio packet at a test boundary.
        duration = limit ? [limit - 0.25, plan.seconds].min : plan.seconds
        marks = video_chapters(dir, plan, duration)
        rate = video_rate(video)
        color = VideoColor.new(video)
        color.read_frames(video_info(dir, plan.input, frames: video.fetch('index'))) if color.inspect_frames?
        with_title_file(file) do
          if layout.layer
            merge_dolby_vision(dir, plan, file, report, marks, layout)
          else
            source = video_reader(plan, layout) unless limit || @video_profile
            mux = plan
            if source
              mux = plan.dup
              probe = plan.input.take_while { |arg| !%w[-playlist -f -i].include?(arg) }
              mux.input = probe + %w[-f mpegts -i pipe:0]
            end
            args = video_command(mux, file, layout, duration, limit, color, rate)
            begin
              write_video(dir, args, duration, report, source)
            rescue EncoderError => e
              # Only salvage an input failure. Output errors, cancellation,
              # encoder failures and skipped titles still use normal cleanup.
              failure = @job_log.input_errors
              raise if limit || !failure[:read_failed] || failure[:output_failed] || !File.size?(file)
              @log.call("#{plan.title} · #{e.message} · Checking the saved portion")
            ensure
              packet_report(plan, layout, source, @job_log.input_errors) unless limit
            end
            errors = @job_log.input_errors unless limit
            if errors && source&.window
              errors[:unresolved] = source.window.events.count { |event| !event.last }
            end
            reorder_video(dir, file, plan.title, report) if @job_log&.timestamp_jump
          end
          check!
          report.call('Verifying 2D', layout.layer ? 0.75 : 0.99, File.size(file))
          raise EncoderError, 'FFmpeg reported a backward MKV timestamp jump' if @job_log&.timestamp_jump
          check_qsv_keyframes(dir, file) if @video_profile && BD3D.qsv_compat?(@video_profile)
          info = video_info(dir, ['-i', file])
          reached = verify_video(info, layout, rate, marks, duration, limit, allow_short: !!errors)
          check_stereo_start(dir, file, layout.tracks.map { |s| { type: s['codec_type'] } })
          incomplete = duration - reached >= 1
          frames = video_info(dir, ['-i', file], frames: 0) if layout.layer || incomplete
          if incomplete && !frames.fetch('frames', []).any? { |frame| frame['media_type'] == 'video' }
            raise Problem, 'No decodable video at the start of the incomplete MKV'
          end
          color.verify!(info['streams'].first) { frames || video_info(dir, ['-i', file], frames: 0) }
          verify_dolby_vision(dir, file, info['streams'].first, frames, duration, report) if layout.layer
          if errors && (incomplete || errors[:count].positive? || errors[:read_failed] || errors[:unresolved].to_i.positive?)
            next video_issue(plan, layout, errors, reached, incomplete)
          end
          @log.call("Verified #{plan.title} · #{layout.tracks.size} audio and subtitle tracks · #{marks.size} " \
                    "#{marks.one? ? 'chapter' : 'chapters'}")
        end
      end
    end

    def video_time(seconds)
      ms = (seconds * 1000).round
      format('%02d:%02d:%02d.%03d', ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    end

    # A transport timestamp is relative to the source clock. A multi-clip
    # playlist can reset it, so use the last progress report in that case.
    def packet_time(plan, layout, packet, reached)
      stream = [layout.primary, *layout.tracks, *layout.secondary].find { |s| s['index'] == packet[:stream] }
      scale = Rational(stream&.dig('time_base'), exception: false)
      start = Float(layout.primary['start_time'], exception: false)
      if plan.segments == 1 && packet[:dts] && scale&.positive? && start
        position = packet[:dts] * scale - start
        return video_time(position) if position.between?(0, plan.seconds)
      end
      approximate_time(packet, reached)
    end

    def packet_report(plan, layout, source, errors)
      streams = [layout.primary, *layout.tracks, *layout.secondary]
      @packet_report ||= []
      source&.window&.events&.each do |byte, pid, why, pts, attempts, repaired|
        tracks = streams.select { |s| s['id'].to_s.to_i(16) == pid }
        names = tracks.map { |s| "stream #{s['index']} #{s['codec_name']}" }.join(', ')
        location = pid ? format('PID 0x%04x %s', pid, names) : 'transport'
        result = repaired ? 'Replaced after recheck' : 'Unresolved · forwarded to FFmpeg'
        start = Float(layout.primary['start_time'], exception: false)
        seconds = pts && start && plan.segments == 1 ? pts.fdiv(90_000) - start : nil
        time = seconds&.between?(0, plan.seconds) ? "~#{video_time(seconds)} · " : ''
        @packet_report << "#{plan.title} · #{time}byte #{byte} · #{location} · #{why} · #{result} · #{attempts}/10 rereads"
      end
      errors[:packets]&.each do |packet|
        stream = streams.find { |s| s['index'] == packet[:stream] }
        time = packet_time(plan, layout, packet, plan.seconds)
        @packet_report << "#{plan.title} · #{time} · stream #{packet[:stream]} #{stream&.dig('codec_name')} · Discarded by FFmpeg"
      end
    end

    def video_issue(plan, layout, errors, reached, incomplete)
      details = [plan.title]
      if errors[:count].positive?
        details << "#{errors[:count]} corrupt packet#{'s' if errors[:count] != 1}"
        timestamp = packet_time(plan, layout, errors, reached)
        details << "First error in stream #{errors[:stream]} at #{timestamp}"
      elsif errors[:unresolved].to_i.positive?
        details << "#{errors[:unresolved]} unresolved transport checks"
      elsif errors[:read_failed]
        details << "Input error at #{approximate_time(errors, reached)}"
      else
        details << 'Input ended early'
      end
      percent = 100.0 * reached / plan.seconds
      details << format('Reached %s of %s (%.1f%%)', video_time(reached), video_time(plan.seconds),
                        incomplete ? [percent, 99.9].min : percent)
      details << 'Saved as .incomplete.mkv' if incomplete
      Stereo::TitleIssue.new(details.join(' · '), reached, incomplete)
    end

    def approximate_time(errors, reached)
      return 'unknown time' unless errors[:position] || errors[:read_failed]
      "~#{video_time((errors[:position] || reached).clamp(0, reached))}"
    end

    # A late packet can arrive after the muxer has already flushed its
    # cluster. Reorder the staged packets once, without reading the disc
    # again. Keep the queue finite even for completely empty PGS tracks.
    def reorder_video(dir, file, title, report)
      check!
      @log.call("#{title} · Backward MKV timestamp jump · Reordering packets without re-encoding")
      Dir.mktmpdir('reorder-', File.dirname(file)) do |work|
        source = File.join(work, 'original.mkv')
        Output.move(file, source)
        size = File.size(source)
        @job_log.start_encode
        args = [@tools.fetch(:ffmpeg), '-nostdin', '-v', 'error', '-xerror', '-n', '-progress', 'pipe:1',
                '-copyts', '-i', source, '-map', '0', '-map_chapters', '0', '-c', 'copy',
                '-max_interleave_delta', INTERLEAVE_US, '-avoid_negative_ts', 'disabled', '-f', 'matroska', file]
        with_stereo_output(file, profile: @video_label) do |describe|
          report.call('Reordering MKV packets', 0.98, size)
          execute(args, dir, quiet: true, error_text: describe) do |tail|
            bytes = File.size?(file).to_i
            fraction = [bytes.fdiv(size), 1.0].min
            report.call('Reordering MKV packets', 0.98 + 0.01 * fraction, size)
            [bytes, tail.bytesize]
          end
        end
      end
    end

    def video_command(plan, file, layout, duration, limit, color, rate)
      video = layout.primary
      args = [@tools.fetch(:ffmpeg), '-nostdin', '-v', 'error', '-xerror', '-n', '-progress', 'pipe:1']
      args.concat(BD3D.device_args(@video_profile)) if @video_profile
      args.concat(['-t', duration.to_s]) if limit
      # Discard packets the demuxer marks as corrupt before -xerror sees
      # them. Keep strict handling of other FFmpeg errors and test clips.
      args.concat(%w[-fflags +discardcorrupt]) unless limit
      args.concat([*plan.input, '-f', 'ffmetadata', '-i', 'chapters.txt', '-map', "0:#{video.fetch('index')}",
                   '-map_chapters', '1', '-c:a', 'copy', '-c:s', 'copy'])
      layout.tracks.each_with_index do |s, i|
        _, codec, lang = layout.expected[i]
        args.concat(['-map', "0:#{s.fetch('index')}", "-metadata:s:#{i + 1}", "language=#{lang}"])
        args.concat(["-c:#{i + 1}", codec]) if codec != s['codec_name']
      end
      unless layout.secondary.empty?
        args.concat(%w[-disposition:v:0 default])
        layout.secondary.each_with_index do |s, i|
          args.concat(['-map', "0:#{s.fetch('index')}", "-disposition:v:#{i + 1}", '0'])
        end
      end
      if @video_profile
        args.concat(color.encode_args(@video_profile, rate))
      else
        args.concat(%w[-c:v copy])
        if @disc[:kind] == 'bluray_3d' && video['codec_name'] == 'h264'
          args.concat(%w[-bsf:v:0 filter_units=remove_types=14|15|20|21|24 -metadata:s:v:0 stereo_mode=mono])
        end
      end
      args.concat(['-t', duration.to_s]) if limit || plan.start
      # Disc PCM can reach the muxer much later than copied audio. Allow
      # extra time on multi-audio titles without waiting for sparse PGS.
      if layout.tracks.size > 1 && layout.tracks.all? { |s| s['codec_type'] == 'audio' }
        args.concat(['-max_interleave_delta', INTERLEAVE_US])
      end
      args.concat(['-f', 'matroska', file])
    end

    def write_video(dir, args, duration, report, source = nil)
      phase = @video_profile ? 'Encoding 2D' : 'Copying 2D'
      with_stereo_output(args.last, profile: @video_label) do |describe|
        report.call(phase, 0, 0, timing: { kind: @video_timing, total: duration }, position: 0)
        execute(args, dir, quiet: true, error_text: describe, video_profile: @video_profile, source: source) do |tail|
          seconds = tail.scan(/^out_time_us=(-?\d+)/).last&.first.to_i.fdiv(1_000_000).clamp(0, duration)
          bytes = File.size?(args.last).to_i
          speed = tail.scan(/^speed=\s*([\d.]+)x/).last&.first
          report.call(source&.phase || phase, 0.98 * seconds / duration, bytes, speed && "#{speed}×", position: seconds)
          [seconds, bytes, tail.bytesize, source&.position, source&.phase]
        end
      end
    end

    def verify_video(info, layout, rate, marks, duration, limit, allow_short: false)
      original = layout.primary
      video, *saved = info.fetch('streams')
      length = info.dig('format', 'duration').to_f
      raise Problem, '2D test exceeds the selected duration' if limit && length > limit
      codec = @video_profile ? (@video_profile['bd3d_codec'] == 'h265' ? 'hevc' : 'h264') : original['codec_name']
      dims = %w[width height]
      stamp = video&.dig('tags', 'DURATION')
      seconds = stamp&.split(':')&.reduce(0.0) { |t, part| 60 * t + part.to_f }
      unless video && video['codec_name'] == codec && video.values_at(*dims) == original.values_at(*dims) &&
             (!rate || (Rational(*video_rate(video)) - Rational(*rate)).abs < 0.01) && seconds &&
             [seconds, length].all? { |s| s.positive? && s < duration + 1 && (allow_short || s > duration - 1) }
        raise Problem, '2D video duration, dimensions, frame rate or codec verification failed'
      end
      unless layout.secondary.empty?
        extra = saved.pop(layout.secondary.size)
        keys = %w[codec_type codec_name width height]
        unless video.dig('disposition', 'default') == 1 && extra.all? { |s| s.dig('disposition', 'default') == 0 } &&
               extra.map { |s| s.values_at(*keys) } == layout.secondary.map { |s| s.values_at(*keys) }
          raise Problem, 'Secondary UHD video verification failed'
        end
      end
      actual = saved.map { |s| [s['codec_type'], s['codec_name'], s.dig('tags', 'language') || 'und', s['channels']] }
      raise Problem, '2D audio or subtitle verification failed' unless actual == layout.expected
      chapters = info.fetch('chapters', [])
      unless chapters.size == marks.size && chapters.zip(marks).all? { |ch, time| (Float(ch.fetch('start_time')) - time).abs < 0.05 }
        raise Problem, '2D chapter verification failed'
      end
      [seconds, length, duration].min
    end
  end
end
