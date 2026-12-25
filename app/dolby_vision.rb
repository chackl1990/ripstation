# frozen_string_literal: true

module RipStation
  # On a UHD disc the HEVC enhancement layer and RPU can occupy a separate
  # transport PID. A player needs them inside the base video track in Matroska.
  module DolbyVision
    # Matroska's legacy Language element uses bibliographic ISO 639-2 codes.
    BIBLIOGRAPHIC = %w[sqi hye eus mya zho ces nld fra kat deu ell isl mkd mri msa fas ron slk bod cym]
                    .zip(%w[alb arm baq bur chi cze dut fre geo ger gre ice mac mao may per rum slo tib wel]).to_h.freeze

    def identify_dolby_input(dir, path)
      json = execute([@tools.fetch(:mkvmerge), '-J', path], dir, quiet: true, capture: 2_097_152) { |s| s.bytesize }
      info = JSON.parse(json)
      container = info.fetch('container', {})
      # mkvmerge -J exits successfully even for an unrecognized input.
      details = %w[recognized supported].map { |key| "#{key}=#{container.fetch(key, 'unknown')}" }
      details << "playlist=#{container.dig('properties', 'playlist') == true}"
      details << "#{info.fetch('tracks', []).size} tracks"
      @log.call("mkvmerge · #{File.basename(path)} · #{details.join(' · ')}")
      info.fetch('warnings', []).each { |message| @log.call("mkvmerge warning · #{message.strip}") }
      errors = info.fetch('errors', [])
      raise Problem, "mkvmerge · #{errors.join(' · ')}" unless errors.empty?
      info
    rescue JSON::ParserError
      raise Problem, "Cannot read mkvmerge report for #{File.basename(path)}"
    end

    def dolby_playlist?(info, plan)
      container = info.fetch('container', {})
      metadata = container.fetch('properties', {})
      return false unless container['recognized'] && container['supported'] && metadata['playlist']

      # mkvmerge can identify a playlist even if some referenced clips
      # could not be located. Do not publish just the surviving segments.
      ids = metadata.fetch('playlist_file', []).map { |path| File.basename(path.tr('\\', '/'), '.*') }
      raise Problem, "mkvmerge clip sequence differs from #{plan.title}" unless ids == plan.items.map(&:first)
      true
    end

    # The transport stream identification uses codec labels, not Matroska codec IDs.
    DIRECT_CODECS = {
      /HEVC|H\.?265/i => 'hevc', /AVC|H\.?264/i => 'h264', /VC-?1/i => 'vc1', /MPEG-?2/i => 'mpeg2video',
      /TrueHD/i => 'truehd', /E-?AC-?3|AC-?3\+/i => 'eac3', /AC-?3/i => 'ac3', /DTS/i => 'dts',
      /PGS|HDMV/i => 'hdmv_pgs_subtitle', /AAC/i => 'aac'
    }.freeze

    def direct_stream(track)
      props = track.fetch('properties')
      name = track.fetch('codec')
      codec = DIRECT_CODECS.find { |pattern, _| pattern.match?(name) }&.last
      codec = "pcm_s#{props['audio_bits_per_sample']}le" if name.match?(/PCM/i)
      raise Problem, "Unsupported mkvmerge codec #{name}" unless codec
      width, height = props['pixel_dimensions'].to_s.split('x').map(&:to_i)
      { 'id' => format('0x%x', props.fetch('stream_id')), 'codec_name' => codec,
        'codec_type' => track.fetch('type').delete_suffix('s'), 'channels' => props['audio_channels'],
        'width' => width, 'height' => height, 'tags' => { 'language' => props['language'] } }
    end

    def direct_playlist(dir, plan, file, report)
      stage = 'Source access'
      exe = @tools[:mkvmerge]
      raise Problem, 'MKVToolNix missing. Check Tools & processes.' unless exe && File.size?(exe)
      playlist = File.join(@disc.fetch(:root), 'BDMV', 'PLAYLIST', plan.title)
      playlist = File.absolute_path(playlist).tr('/', File::ALT_SEPARATOR || '/')
      stage = 'Playlist identification'
      info = identify_dolby_input(dir, playlist)
      raise Problem, "mkvmerge cannot open #{plan.title} directly" unless dolby_playlist?(info, plan)
      stage = 'Track identification'
      streams = info.fetch('tracks').map { |track| direct_stream(track) }
      # mkvmerge reads MPLS cuts itself. No raw clip timestamp comparison is needed.
      layout = video_streams(plan.dup.tap { |copy| copy.start = nil }, streams)
      marks = plan.chapters.take_while { |sec| sec < plan.seconds }
      stage = 'MKV muxing'
      mux_dolby_playlist(dir, plan, file, report, marks, layout, playlist, info, direct: true)
      stage = 'Output verification'
      check!
      report.call('Verifying 2D', 0.99, File.size(file))
      saved = video_info(dir, ['-i', file])
      video = saved.fetch('streams').first
      raise Problem, 'No video in saved MKV' unless video
      video_rate(video)
      reached = verify_video(saved, layout, plan.rate, marks, plan.seconds, nil, allow_short: true)
      check_stereo_start(dir, file, layout.tracks.map { |s| { type: s['codec_type'] } })
      incomplete = plan.seconds - reached >= 1
      dv = video.fetch('side_data_list', []).any? { |s| s['side_data_type'] == 'DOVI configuration record' }
      verify_layers = dv || layout.layer || plan.dv
      if verify_layers || incomplete
        frames = video_info(dir, ['-i', file], frames: 0)
        raise Problem, 'No decodable opening frames' unless frames.fetch('frames', []).any? { |f| f['media_type'] == 'video' }
        verify_dolby_vision(dir, file, video, frames, plan.seconds, report) if verify_layers
      end
      return video_issue(plan, layout, { count: 0 }, reached, true) if incomplete
      @log.call("Verified #{plan.title} · MKVToolNix Direct")
    rescue Cancelled, Conflict
      raise
    rescue Problem, SystemCallError, KeyError => e
      reason = e.message
      stage = video_error_stage(reason, stage)
      raise Problem, "#{stage} · #{reason}"
    end

    def merge_dolby_vision(dir, plan, file, report, marks, layout)
      exe = @tools[:mkvmerge]
      unless exe && File.size?(exe)
        raise Problem, 'Dolby Vision needs mkvmerge. Retry MKVToolNix under Settings → Tools & processes.'
      end
      playlist = File.join(@disc.fetch(:root), 'BDMV', 'PLAYLIST', plan.title)
      playlist = playlist.tr('/', '\\') if Gem.win_platform?
      clips = plan.items.map { |item| "#{item.first}.m2ts" }
      @log.call("Checking separate UHD layers with mkvmerge · #{plan.title} · #{clips.join(' + ')}")
      info = identify_dolby_input(dir, playlist)
      if dolby_playlist?(info, plan)
        return mux_dolby_playlist(dir, plan, file, report, marks, layout, playlist, info)
      end
      unless @cfg['uhd_stage_playlist']
        raise Problem, "mkvmerge did not recognize #{plan.title} · Temporary copy disabled in UHD destination settings"
      end

      check!
      prepare_stereo_output(file)
      Dir.mktmpdir('DV-', File.dirname(file)) do |work|
        staged = stage_dolby_playlist(work, plan, report)
        info = identify_dolby_input(dir, staged)
        raise Problem, "mkvmerge did not recognize the temporary copy of #{plan.title}" unless dolby_playlist?(info, plan)
        mux_dolby_playlist(dir, plan, file, report, marks, layout, staged, info, start: 0.4)
      end
    end

    # Keep the original transport packets, including both HEVC layers. A new
    # play item can restart its time stamps, so preserve the clip boundaries
    # and give mkvmerge the original navigation table, never one long M2TS.
    def stage_dolby_playlist(work, plan, report)
      source = File.join(@disc.fetch(:root), 'BDMV')
      clips = plan.items.map { |item| "#{item.first}.m2ts" }
      sizes = clips.map { |name| File.size(File.join(source, 'STREAM', name)) }
      unless clips.uniq.size == clips.size && sizes.all? { |size| size.positive? && (size % 6144).zero? }
        raise Problem, 'Temporary UHD copy needs distinct, complete Blu-ray clips'
      end
      total = sizes.sum
      @log.call("Preparing #{plan.title} in the destination · #{clips.size} clips · #{total} bytes")
      phase = 'Preparing Dolby Vision'
      report.call(phase, 0, 0, timing: { kind: :stage_dolby, total: total, partial: true }, position: 0)
      # Use the same input as the successful FFprobe scan. The data demuxer
      # copies sectors without re-encoding or rewriting the stream IDs.
      input = plan.start ? ['-i', plan.input.last] : plan.input
      args = [@tools.fetch(:ffmpeg), '-nostdin', '-v', 'error', '-xerror', '-n', '-progress', 'pipe:1',
              '-f', 'data', '-raw_packet_size', '2048', *input, '-map', '0:d', '-c', 'copy']
      parts = clips.each_index.map { |i| format('clip-%05d.m2ts', i) }
      if clips.one?
        args.concat(['-f', 'data', parts.first])
      else
        sectors = 0
        cuts = sizes[0...-1].map { |size| sectors += size / 2048 }
        args.concat(['-bsf:d', 'setts=pts=N:dts=N:duration=1', '-f', 'segment', '-segment_format', 'data',
                     '-segment_frames', cuts.join(','), '-break_non_keyframes', '1', 'clip-%05d.m2ts'])
      end
      index = completed = 0
      execute(args, work, quiet: true, error_text: BD3D.method(:error_text)) do
        while index < parts.size && File.size?(File.join(work, parts[index])) == sizes[index]
          completed += sizes[index]
          index += 1
        end
        bytes = completed + (index < parts.size ? File.size?(File.join(work, parts[index])).to_i : 0)
        report.call(phase, 0.4 * [bytes.fdiv(total), 1].min, bytes, position: bytes)
        bytes
      end
      check!
      unless Dir.children(work).sort == parts && parts.map { |part| File.size(File.join(work, part)) } == sizes
        raise Problem, 'Temporary UHD copy does not match the complete playlist segments'
      end
      bd = File.join(work, 'BDMV')
      FileUtils.mkdir_p(File.join(bd, 'PLAYLIST'))
      Dir.mkdir(File.join(bd, 'STREAM'))
      clips.zip(parts).each { |name, part| File.rename(File.join(work, part), File.join(bd, 'STREAM', name)) }
      FileUtils.copy_file(File.join(source, 'index.bdmv'), File.join(bd, 'index.bdmv'))
      playlist = File.join(bd, 'PLAYLIST', plan.title)
      FileUtils.copy_file(File.join(source, 'PLAYLIST', plan.title), playlist)
      Gem.win_platform? ? playlist.tr('/', '\\') : playlist
    end

    def mux_dolby_playlist(dir, plan, file, report, marks, layout, playlist, info, start: 0.0, direct: false)
      options = dolby_track_options(info.fetch('tracks'), layout)
      args = [@tools.fetch(:mkvmerge), '--gui-mode', '--abort-on-warnings', '-o', file]
      unless marks.empty?
        # mkvmerge normally ignores chapter marks near the end of a playlist.
        chapters = marks.each_with_index.map do |start, i|
          hours, rest = (start * 1000).round.divmod(3_600_000)
          format("CHAPTER%02d=%02d:%02d:%02d.%03d\nCHAPTER%02dNAME=Chapter %d\n",
                 i + 1, hours, rest / 60_000, rest / 1000 % 60, rest % 1000, i + 1, i + 1)
        end
        File.binwrite(File.join(dir, 'marks.txt'), chapters.join)
        args.concat(["--chapters", File.join(dir, "marks.txt")])
      end
      args.concat([*options, '--no-chapters', playlist])
      @log.call(direct ? "MKVToolNix Direct · #{plan.title}" : "Combining Dolby Vision layers without re-encoding · #{plan.title}")
      with_stereo_output(file, profile: @video_label) do
        phase = direct ? 'MKVToolNix Direct' : 'Merging Dolby Vision'
        report.call(phase, start, 0, timing: { kind: :copy_2d, total: plan.seconds, partial: true }, position: 0)
        execute(args, dir, quiet: true) do |tail|
          progress = tail.scan(/#GUI#progress (\d+)%/).last&.first.to_f.clamp(0, 100) / 100
          bytes = File.size?(file).to_i
          report.call(phase, start + progress * (0.75 - start), bytes, position: progress * plan.seconds)
          [progress, bytes]
        end
      end
    end

    def dolby_track_options(identified, layout)
      # mkvmerge hides the enhancement track only when it has paired it.
      # Match by transport PID, never by FFprobe's unrelated stream indices.
      videos = identified.select { |s| s['type'] == 'video' }
      unless videos.size == layout.secondary.size + 1
        raise Problem, 'mkvmerge could not combine the UHD video streams into one Dolby Vision track'
      end
      by_pid = identified.group_by { |s| s.dig('properties', 'stream_id') }
      ids = []
      args = []
      pids = [(layout.primary['id'] || '0x1011').to_i(16)] + (layout.tracks + layout.secondary).map { |s| s.fetch('id').to_i(16) }
      pids.each_with_index do |pid, i|
        track = by_pid[pid]&.shift
        raise Problem, format('mkvmerge missing PID 0x%x', pid) unless track
        id = track.fetch('id')
        ids << "0:#{id}"
        if i.zero? || i > layout.tracks.size
          raise Problem, 'Unexpected Dolby Vision video layout' unless track['type'] == 'video'
          args.concat(['--default-track-flag', "#{id}:#{i.zero? ? 1 : 0}"])
        else
          entry = layout.expected[i - 1]
          # FFprobe may see zero channels for the AC-3 core of a TrueHD
          # stream on disc. Verify against mkvmerge's independent probe.
          if entry[0] == 'audio' && !entry[3].to_i.positive?
            entry[3] = track.dig('properties', 'audio_channels')
            raise Problem, 'Unknown UHD audio channel count' unless entry[3].to_i.positive?
          end
          entry[2] = BIBLIOGRAPHIC.fetch(entry[2], entry[2])
          args.concat(['--language', "#{id}:#{entry[2]}"])
        end
      end
      raise Problem, 'Unexpected extra tracks in UHD playlist' unless ids.size == identified.size
      ['--track-order', ids.join(','), *args]
    end

    def verify_dolby_vision(dir, file, video, frames, duration, report)
      config = video.fetch('side_data_list', []).find { |s| s['side_data_type'] == 'DOVI configuration record' }
      unless config && config['dv_profile'] == 7 && %w[bl el rpu].all? { |name| config["#{name}_present_flag"] == 1 }
        raise Problem, 'Dolby Vision Profile 7 with base layer, enhancement layer and RPU required'
      end
      unless frames.fetch('frames', []).any? { |f| f.fetch('side_data_list', []).any? { |s| s['side_data_type'] == 'Dolby Vision RPU Data' } }
        raise Problem, 'No Dolby Vision RPU detected in opening frames'
      end

      # A configuration record alone cannot prove that the enhancement data
      # continues to the end. Split the video packets by HEVC NAL type and
      # compare their timestamps. Only a text report is written locally.
      phase = 'Verifying Dolby Vision'
      size = File.size(file)
      report.call(phase, 0.75, size, timing: { kind: :verify_dolby, total: duration }, position: 0)
      args = [@tools.fetch(:ffmpeg), '-nostdin', '-v', 'error', '-xerror', '-n', '-progress', 'pipe:1', '-i', file]
      %w[0-31 63 62].each_with_index do |types, i|
        args.concat(['-map', '0:v:0', "-bsf:v:#{i}", "hevc_mp4toannexb,filter_units=pass_types=#{types}"])
      end
      path = File.join(dir, 'layers.txt')
      execute(args + ['-c', 'copy', '-f', 'framecrc', path], dir, quiet: true) do |tail|
        seconds = tail.scan(/^out_time_us=(-?\d+)/).last&.first.to_i.fdiv(1_000_000).clamp(0, duration)
        report.call(phase, 0.75 + 0.24 * seconds / duration, size, position: seconds)
        [seconds, File.size?(path)]
      end
      count = check_dolby_packets(File.foreach(path))
      total = video.dig('tags', 'NUMBER_OF_FRAMES').to_i
      raise Problem, 'Incomplete Dolby Vision packet report' if total.positive? && total != count
      @log.call("Verified Dolby Vision Profile 7 · BL + EL + RPU · #{count} frames")
    end

    def check_dolby_packets(lines)
      pending = {}
      count = 0
      lines.each_with_index do |line, i|
        check! if (i % 4096).zero?
        next if line.start_with?('#')
        match = line.match(/\A([012]),\s*-?\d+,\s*(-?\d+),\s*\d+,\s*(\d+),/)
        raise Problem, 'Invalid Dolby Vision packet report' unless match && match[3].to_i.positive?
        stamp = match[2]
        bit = 1 << match[1].to_i
        seen = pending.fetch(stamp, 0)
        raise Problem, 'Duplicate Dolby Vision packet' if seen.anybits?(bit)
        if (seen | bit) == 7
          pending.delete(stamp)
          count += 1
        else
          pending[stamp] = seen | bit
        end
      end
      raise Problem, 'Missing Dolby Vision base, enhancement or RPU packets' if count.zero? || !pending.empty?
      count
    end
  end
end
