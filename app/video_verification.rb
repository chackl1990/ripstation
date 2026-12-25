# frozen_string_literal: true

module RipStation
  # FFprobe packet PTS are presentation timestamps. Video packets can arrive
  # in decode order, so wait for reordered pictures before comparing intervals.
  class VideoVerification
    FILE = 'VideoRipVerificationReport.txt'
    EDGE = 0.080
    GAP = 0.0025 # Matroska time-base rounding
    LIMIT = 200

    class Track
      attr_reader :start, :finish, :type, :count, :events, :peak, :missing, :total, :label

      def initialize(stream)
        @type = stream.fetch('codec_type')
        @label = [@type.capitalize, "##{stream['index']}", stream['codec_name'], stream.dig('tags', 'language'),
                  stream['channel_layout']].compact.join(' · ')
        rate = Rational(stream['avg_frame_rate'], exception: false)
        @frame_duration = 1.0 / rate if @type == 'video' && rate&.positive?
        @events = []
        @pending = []
        @count = @missing = @total = 0
        @peak = 0.0
      end

      def add(pts, duration)
        @count += 1
        @missing += 1 unless pts && duration&.positive?
        return unless pts
        if type == 'video'
          @pending.insert(@pending.bsearch_index { |p, _| p > pts } || @pending.size, [pts, duration])
          accept(*@pending.shift) if @pending.size > 16
        else
          accept(pts, duration)
        end
      end

      def flush
        @pending.each { |packet| accept(*packet) }
        @pending.clear
      end

      def record(time, delta, reason)
        @total += 1
        @peak = [@peak, delta.abs].max
        @events << [time, delta, reason] if @events.size < LIMIT
      end

      def accept(pts, duration)
        @start ||= pts
        if @next
          delta = pts - @next
          record([pts, @next].min, delta, delta.positive? ? 'Gap' : 'Overlap') if delta.abs > GAP
        end
        # A remuxer can extend the previous picture across a missing frame.
        if @frame_duration && duration && duration > @frame_duration * 1.5
          record(pts, duration - @frame_duration, 'Long frame (extra)')
        end
        @next = pts + duration if duration&.positive?
        @next = nil unless duration&.positive?
        @finish = [@finish || pts, @next || pts].max
      end
    end

    attr_reader :packets, :warning

    def initialize(info)
      @tracks = {}
      info.fetch('streams').each do |stream|
        next unless %w[video audio].include?(stream['codec_type'])
        next if stream.dig('disposition', 'attached_pic') == 1
        @tracks[stream.fetch('index')] = Track.new(stream)
      end
      @video = @tracks.values.find { |t| t.type == 'video' }
      @chapters = info.fetch('chapters', []).size
      @packets = 0
      @warning = false
    end

    def feed(line)
      return if line.strip.empty?
      unless line.match?(/\A\d+\|/)
        @diagnostic ||= line.strip.force_encoding('UTF-8').scrub[0, 250]
        return
      end
      index, pts, duration = line.split('|', 4)
      @packets += 1
      @tracks[index.to_i]&.add(Float(pts, exception: false), Float(duration, exception: false))
    end

    def clock(value)
      ms = (value.abs * 1000).round
      format('%s%02d:%02d:%02d.%03d', value.negative? ? '-' : '', ms / 3_600_000, ms / 60_000 % 60, ms / 1000 % 60, ms % 1000)
    end

    def render
      @tracks.each_value(&:flush)
      raise Problem, 'No video timestamps available' unless @video&.start
      lines = ["Chapters  #{@chapters}"]
      if @diagnostic
        lines << "FFprobe warning · #{@diagnostic}"
        @warning = true
      end
      @tracks.each_value do |track|
        bad = track.missing.positive? || track.peak > 0.008 || !track.start
        facts = []
        if track.start
          facts << "  Start #{clock(track.start)}   End #{clock(track.finish)}   Duration #{clock(track.finish - track.start)}"
          if track.type == 'audio'
            first = track.start - @video.start
            last = track.finish - @video.finish
            bad ||= [first.abs, last.abs, (last - first).abs].max > EDGE
            facts << format('  Audio minus video   Start %+.1f ms   End %+.1f ms   Change %+.1f ms',
                            first * 1000, last * 1000, (last - first) * 1000)
          end
        end
        facts << "  #{track.count} packets · #{track.missing} missing timestamps or durations"
        facts << format('  %d discontinuities · Largest %.1f ms', track.total, track.peak * 1000)
        track.events.each do |time, delta, reason|
          facts << format('    %s   %-8s %+.1f ms', clock(time), reason, delta * 1000)
        end
        facts << "  Showing first #{LIMIT} events" if track.total > LIMIT
        @warning ||= bad
        lines.push('', "#{bad ? 'REVIEW' : 'OK'}   #{track.label}", *facts)
      end
      lines << 'No audio tracks available for comparison.' unless @tracks.values.any? { |t| t.type == 'audio' }
      lines
    end
  end

  module VideoReports
    def verify_video_folder(folder)
      files = Dir.children(folder).grep(/\.mkv\z/i).sort
      return if files.empty?
      @verified_stereo = true # Keep completed MKVs if saving the report fails.
      lines = []
      @timing_warning = false
      Dir.mktmpdir('ripstation-timing-') do |dir|
        files.each_with_index do |name, index|
          check!
          file = File.join(folder, name)
          raise Conflict, 'Unexpected MKV in output folder' if File.symlink?(file) || !File.file?(file)
          lines.push('', '=' * 64, name, '-' * 64)
          if name.downcase.end_with?('.incomplete.mkv')
            lines << 'REVIEW   Incomplete title. Timing covers only the saved portion.'
            @timing_warning = true
          end
          phase = "Checking synchronization · #{index + 1}/#{files.size}"
          @progress.call(phase: phase)
          begin
            scan = VideoVerification.new(video_info(dir, ['-i', file]))
            args = [@tools.fetch(:ffprobe), '-v', 'error', '-show_entries', 'packet=stream_index,pts_time,duration_time',
                    '-of', 'compact=p=0:nk=1', file]
            execute(args, dir, quiet: true, lines: scan.method(:feed)) do |_|
              @progress.call(phase: "#{phase} · #{scan.packets} packets")
              scan.packets
            end
            lines.concat(scan.render)
            @timing_warning ||= scan.warning
          rescue Cancelled, Conflict
            raise
          rescue Problem, SystemCallError, JSON::ParserError, KeyError => e
            lines << "REVIEW   Timing check unavailable · #{e.message}"
            @timing_warning = true
          end
        end
      end
      summary = @timing_warning ? 'Review timing warnings' : 'No timing anomalies detected'
      @video_report = ['RipStation  |  Video timing report', summary,
                       'Gaps above 2.5 ms are listed. Review above 8 ms or for audio offsets or changes above 80 ms.',
                       'Positive offsets mean later audio. Intentional edits can trigger warnings.',
                       'Packet timing cannot verify lip sync, missing content or decoding quality.',
                       *lines, ''].join("\r\n")
      File.open(File.join(folder, VideoVerification::FILE), 'wbx') { |io| io.write(@video_report) }
    end

    def video_with_report
      result = video
      if @video_report
        result[:video_report] = @video_report
        if @timing_warning
          result[:stereo_warning] = true
          result[:message] += ' · Review video timing report'
        end
      end
      result
    end
  end
end
