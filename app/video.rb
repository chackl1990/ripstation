# frozen_string_literal: true

require_relative 'disc_folders'
require_relative 'bd3d'
require_relative 'preview'
require_relative 'stereo'
require_relative 'ffmpeg_video'
require_relative 'video_verification'

module RipStation
  # Stage the whole set of titles alongside the final directory. A failed
  # episode must never leave a partially published season on the NAS.
  module Video
    include Preview
    include Stereo
    include FFmpegVideo
    include VideoReports

    def video
      raise Problem, 'Invalid source drive' unless @disc[:folder] || @disc[:letter].to_s.match?(/\A[A-Z]\z/)
      return ffmpeg_video if Targets.playlist_2d?(@cfg, @disc)
      return preview if Targets.preview?(@cfg, @disc)
      return full_stereo if @disc[:kind] == 'bluray_3d' && !Targets.base_view?(@cfg, @disc)

      target = File.join(@dir, Targets.clean(@disc[:label]))
      return selectable_makemkv(target) if @select_titles && @disc[:kind] != 'vcd'
      create_work_directory('Video')
      @progress.call(path: target, phase: 'Reading titles')
      expected = @disc[:kind] == 'vcd' ? remux_tracks : save_titles
      files = Dir.children(@partial).grep(/\.mkv\z/i).map { |name| File.join(@partial, name) }
      raise Problem, 'No MKV titles saved. Check media and minimum length.' if files.empty?
      raise Problem, 'Incomplete MKV title set' unless files.size == expected

      remux_left = files.sum { |file| File.size(file) } if Targets.base_view?(@cfg, @disc)
      files.each_with_index do |file, i|
        check!
        if remux_left
          remux_left -= File.size(file)
          save_base_view(file, i + 1, files.size, remux_left)
        end
        @progress.call(phase: "Checking MKV #{i + 1} of #{files.size}")
        probe = [@tools.fetch(:ffprobe), '-v', 'error', '-select_streams', 'v:0',
                 '-show_entries', 'stream=codec_type:format=format_name,duration', '-of', 'default=nw=1', file]
        info = execute(probe, @partial, quiet: true) { |tail| tail.bytesize }
        unless info.match?(/^format_name=matroska\b/) && info.match?(/^codec_type=video\b/) && info[/^duration=([\d.]+)/, 1].to_f.positive?
          raise Problem, "Invalid MKV title #{i + 1}"
        end
      end
      bytes = files.sum { |f| File.size(f) }
      prefix = nil
      target = finish_output(@partial, target) do |title|
        unless @disc[:kind] == 'vcd'
          prefix = title
          Output.name_titles(@partial, title)
        end
        verify_video_folder(@partial)
      end
      titles = "#{files.size} #{files.one? ? 'title' : 'titles'}"
      source = @disc[:kind] == 'vcd' ? 'FFmpeg' : 'MakeMKV'
      source += ' · 2D' if Targets.base_view?(@cfg, @disc)
      { state: 'completed', path: target, bytes: bytes, title_prefix: prefix,
        message: "#{source} saved #{titles} · MKV verification passed" }
    end

    def makemkv_source
      exe = @tools[:makemkv]
      raise Problem, 'MakeMKV missing. Run install\\update.bat on this PC.' unless exe && File.file?(exe)
      # Virtual drives are not always exposed as optical devices to MakeMKV.
      source = if @disc[:folder]
                 "file:#{DiscFolders.index(@disc[:root], @disc[:kind])}"
               elsif @disc[:image_path]
                 "iso:#{@disc[:image_path]}"
               else
                 "dev:#{@disc[:letter]}:"
               end
      [[exe, '--robot', '--noscan', '--messages=-stdout', '--progress=-stdout',
        "--minlength=#{60 * @cfg.fetch('min_minutes')}"], source]
    end

    MakeTitle = Struct.new(:title, :id, :seconds, :chapters, :segments)

    def makemkv_plans(text)
      titles = {}
      text.each_line do |line|
        match = line.match(/\ATINFO:(\d+),(8|9|16|25),\d+,"([^"]*)"/)
        next unless match
        (titles[match[1]] ||= {})[match[2]] = match[3]
      end
      names = titles.values.map { |fields| fields['16']&.downcase }.tally
      titles.filter_map do |id, fields|
        length = fields['9']
        next unless length&.match?(/\A\d+:\d\d:\d\d\z/)
        seconds = length.split(':').reduce(0) { |sum, n| sum * 60 + n.to_i }
        next if seconds.zero? || seconds < @cfg.fetch('min_minutes') * 60
        name = fields['16']&.downcase
        if name&.match?(/\A\d{5}\.mpls\z/)
          name += " · Title #{id}" if names[name] > 1
        else
          name = "MakeMKV title #{id}"
        end
        MakeTitle.new(name, id, seconds, Array.new(fields['8'].to_i.clamp(0, 65535)), fields['25'].to_i)
      end
    end

    def selectable_makemkv(target)
      args, source = makemkv_source
      @progress.call(phase: 'Reading MakeMKV titles', path: target)
      text = execute([*args, 'info', source], @dir, quiet: true, capture: 16_777_216,
                     error_text: method(:makemkv_error)) { |tail| tail.bytesize }
      raise Problem, 'MakeMKV title list too large' if text.bytesize >= 16_777_216
      plans = makemkv_plans(text)
      raise Problem, "MakeMKV found no qualifying titles · #{makemkv_error(text)}" if plans.empty?
      save_video_titles(plans, [], target, 'MakeMKV', 'MakeMKV', timing: :copy_2d) do |plan, file, report|
        with_title_file(file) do
          raise Conflict, 'Source missing or changed since MakeMKV scan' if @same_disc && !@same_disc.call
          Dir.mktmpdir('title-', @partial) do |dir|
            count = save_titles(plan.id, dir, report)
            files = Dir.children(dir).grep(/\.mkv\z/i)
            raise Problem, 'Expected one MakeMKV title' unless count == 1 && files.one?
            input = File.join(dir, files.first)
            raise Conflict, 'Unexpected MakeMKV output' if File.symlink?(input) || !File.file?(input)
            save_base_view(input, 1, 1, 0) if Targets.base_view?(@cfg, @disc)
            info = probe_test(dir, input, 'matroska')
            unless info.fetch('streams').any? && info.dig('format', 'duration').to_f.positive?
              raise Problem, 'MakeMKV output verification failed'
            end
            Output.move(input, file)
          end
        end
      end
    end

    def save_titles(id = 'all', dir = @partial, report = nil)
      options, source = makemkv_source
      args = [*options, 'mkv', source, id, dir]
      # Use the numeric fields. The displayed messages may be translated.
      base_view = Targets.base_view?(@cfg, @disc)
      started = false
      result = execute(args, dir, quiet: true, error_text: method(:makemkv_error)) do |tail|
        bytes = video_bytes(dir)
        progress = tail.scan(/^PRGV:(\d+),(\d+),(\d+)/).last
        if progress && progress[2].to_i.positive?
          percent = 100.0 * progress[1].to_i / progress[2].to_i
          if report
            report.call('Saving MakeMKV title', percent / 100, bytes)
            next [bytes, progress]
          end
          # Scanning the disc can take minutes before the first PRGV.
          unless started
            @progress.call(phase: 'Saving MKV titles', timing: { partial: base_view })
            started = true
          end
          # Keep the optional 2D remux on the same bar. Its timing is independent.
          overall = base_view ? percent * 0.75 : percent
          @progress.call(bytes: bytes, position: percent, percent: [overall, 99.9].min)
        end
        [bytes, progress, tail.byteslice(-120, 120)]
      end
      # MakeMKV can exit 0 even if only some titles were saved.
      if result.match?(/^MSG:(?:5003|5004|5037),/)
        raise Problem, ['MakeMKV reported failed titles', makemkv_error(result)].reject(&:empty?).join(' · ')
      end
      count = result.scan(/^MSG:(?:5005|5036),\d+,1,.*,"(\d+)"\s*$/).last
      raise Problem, 'No successful MakeMKV report. Check media and minimum length.' unless count
      count.first.to_i
    end

    # Blu-ray MVC carries a backward-compatible AVC view. Keep it even if
    # the user's MakeMKV profile also selected the dependent MVC view.
    # Only remux the staged title. Never rewrite a source image or re-encode.
    def save_base_view(input, index, count, later_bytes)
      info = probe_test(@partial, input, 'matroska')
      stream = info.fetch('streams').first
      # A stereo disc can include ordinary MPEG-2 or VC-1 bonus titles.
      return if stream && %w[mpeg2video vc1].include?(stream['codec_name'])
      raise Problem, "No AVC base view in title #{index}" unless stream && stream['codec_name'] == 'h264'
      output = File.join(@partial, "2d-#{SecureRandom.hex(6)}.partial")
      args = [@tools.fetch(:ffmpeg), '-nostdin', '-v', 'error', '-xerror', '-n', '-progress', 'pipe:1', '-i', input,
              '-map', '0:V:0', '-map', '0:a?', '-map', '0:s?', '-map', '0:t?', '-map_chapters', '0',
              '-c', 'copy', '-bsf:v:0', 'filter_units=remove_types=14|15|20|21|24',
              '-metadata:s:v:0', 'stereo_mode=mono', '-f', 'matroska', output]
      total = File.size(input)
      num, den = stream['avg_frame_rate'].to_s.split('/').map(&:to_f)
      frames = info.dig('format', 'duration').to_f * num / den if den&.positive?
      @progress.call(phase: "Saving 2D MKV #{index} of #{count}", bytes: 0, position: 0,
                     timing: { kind: :remux_2d, total: total, later: { remux_2d: later_bytes } })
      execute(args, @partial, quiet: true) do |tail|
        bytes = File.size?(output).to_i
        # Removing the second view can make the output far smaller than the input.
        frame = tail.scan(/^frame=\s*(\d+)/).last&.first.to_i
        fraction = frames&.positive? ? frame / frames : bytes.fdiv(total)
        fraction = fraction.clamp(0, 1)
        @progress.call(bytes: bytes, position: total * fraction,
                       percent: [99.9, 75.0 + 25.0 * (index - 1 + fraction) / count].min)
        [bytes, frame]
      end
      video = probe_test(@partial, output, 'matroska').fetch('streams').first
      unless video && video['codec_name'] == 'h264' && [nil, 'mono'].include?(video.dig('tags', 'stereo_mode')) &&
             video.values_at('width', 'height') == stream.values_at('width', 'height')
        raise Problem, "2D validation failed for title #{index}"
      end
      File.rename(output, input)
    ensure
      FileUtils.rm_f(output) if output
    end

    def makemkv_error(text)
      # Only the first quoted MSG field is rendered text. The following
      # fields repeat the translation template and its substitutions.
      text.split(/[\r\n]+/).filter_map do |line|
        next if line.match?(/\A(?:PRG[VCT]|MSG:(?:5005|5036),)/)
        if (match = line.match(/\AMSG:\d+,\d+,\d+,"((?:[^"\\]|\\.|"")*)"/))
          match[1].gsub(/""|\\"/, '"')
        elsif !line.match?(/\A[A-Z]+:/)
          line.strip
        end
      end.reject(&:empty?).uniq.last(3).join(' · ')
    end

    def remux_tracks
      tracks = Media.vcd_tracks(@disc.fetch(:root))
      raise Problem, 'No Video CD or SVCD tracks found' if tracks.empty?
      sizes = tracks.map { |path| File.size(path) }
      total = sizes.sum
      raise Problem, 'Empty video tracks' if total.zero?
      done = written = 0
      tracks.each_with_index do |source, i|
        check!
        file = File.join(@partial, format('Track %02d.mkv', i + 1))
        args = [@tools[:ffmpeg], '-nostdin', '-v', 'error', '-xerror', '-n', '-fflags', '+genpts', '-i', source,
                '-map', '0:v:0', '-map', '0:a?', '-c', 'copy', file]
        @progress.call(phase: "Saving track #{i + 1} of #{tracks.size}", bytes: written, position: 0,
                       timing: { kind: :vcd, total: sizes[i], later: { vcd: total - done - sizes[i] } })
        execute(args, @partial) do
          bytes = File.size?(file).to_i
          @progress.call(bytes: written + bytes, position: bytes,
                         percent: [99.9, 100.0 * (done + [bytes, sizes[i]].min) / total].min)
          bytes
        end
        written += File.size(file)
        done += sizes[i]
      end
      tracks.size
    end

    def video_bytes(dir = @partial)
      Dir.children(dir).grep(/\.mkv\z/i).sum { |name| File.size?(File.join(dir, name)).to_i }
    end
  end
end
