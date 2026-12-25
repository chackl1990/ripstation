# frozen_string_literal: true

require 'open3'
require_relative 'store'
require_relative 'output'
require_relative 'video'
require_relative 'audio'

module RipStation
  class NetworkCopyFailed < Problem; end
  class DiscReadFailed < Problem; end

  class Task
    include Video
    include Audio

    def initialize(tools, disc, cfg, cancel, log, same_disc: nil, automation: -> { cfg }, final_name: nil,
                   audio_drive: nil, choose_audio: nil, album_lookup: nil, album_title: nil, job_log: nil, select_titles: false, &progress)
      @tools, @disc, @cfg, @cancel, @log, @progress = tools, disc, cfg, cancel, log, progress
      @select_titles = select_titles
      @job_log = job_log
      @same_disc = same_disc
      @automation = automation
      @final_name = final_name
      @audio_drive = audio_drive
      @choose_audio = choose_audio
      @album_lookup = album_lookup
      @album_title = album_title
    end

    def run
      raise Problem, 'Disc folders require MKV output' if @disc[:folder] && !Targets.mkv?(@cfg, @disc)
      if Targets.preview?(@cfg, @disc) && !Targets.mkv?(@cfg, @disc)
        raise Problem, 'Full-disc imaging disabled in 3D test mode'
      end
      @dir = Targets.directory(@cfg, @disc)
      FileUtils.mkdir_p(@dir)
      check!
      return video_with_report if Targets.mkv?(@cfg, @disc)
      %w[audio mixed].include?(@disc[:kind]) ? audio : iso
    rescue SystemCallError, Problem => e
      # Never retry the entire disc after a final rename or move failed.
      raise if !@verified_stereo || e.is_a?(Cancelled) || e.is_a?(EncoderError)
      raise EncoderError, "Saved MKVs retained at #{@partial} · #{e.message}"
    ensure
      cleanup_partial($!)
    end

    def cleanup_partial(error)
      return unless @partial && File.exist?(@partial)
      if @verified_stereo
        @log.call("Saved MKVs retained at #{@partial}")
        @progress.call(path: @partial)
        return
      end
      failed_iso = @iso_partial && error && !error.is_a?(Cancelled)
      # Network imaging reserves a zero-length file before opening the disc.
      # Do not keep one empty reservation for each failed startup attempt.
      if @iso_partial && error.is_a?(DriveNotReady) && File.zero?(@partial)
        File.unlink(@partial)
        return
      end
      settings = @automation.call
      if @retained_tracks
        # Never delete the finished album, even if the share is briefly
        # unavailable or keeping incomplete reads is disabled.
        return if settings['keep_partial'] || !File.directory?(@retained_tracks)
        Dir.children(@partial).each do |name|
          next if name.casecmp?(File.basename(@retained_tracks))
          FileUtils.remove_entry(File.join(@partial, name))
        end
      elsif !@published && (settings['keep_partial'] || (failed_iso && settings['keep_failed_iso']))
        # An empty work directory has nothing to inspect. rmdir also refuses
        # to remove it if a file appears between the check and removal.
        if File.directory?(@partial) && Dir.empty?(@partial)
          Dir.rmdir(@partial)
          return
        end
        @log.call("Incomplete output retained at #{@partial}")
        if @iso_partial
          bytes = File.size(@partial)
          @progress.call(path: @partial, bytes: bytes, percent: [99.9, 100.0 * bytes / @disc[:size]].min)
        end
      else
        FileUtils.remove_entry(@partial)
      end
    rescue SystemCallError => e
      @log.call("Partial cleanup failed: #{e.message}")
    end

    def check!
      raise Cancelled, 'Cancelled by operator' if @cancel.call
      @active_titles&.check_skip!
    end

    def clock
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    # Drain both pipes while the child is alive. Never wait for a newline:
    # dd and CUETools overwrite progress lines with carriage returns.
    def execute(argv, dir, quiet: false, error_text: nil, capture: 16_384, stereo: false, video_profile: nil, source: nil, lines: nil)
      windows_reader = argv[1] == WINDOWS_ISO_READER
      program = windows_reader ? 'Windows Reader' : File.basename(argv.first)
      if @job_log && argv.first == @tools[:ffmpeg] && argv.include?('-xerror')
        ffmpeg = @job_log
        ffmpeg.write('Starting FFmpeg')
        argv = argv.dup
        argv[argv.index('-v') + 1] = 'level+info'
        argv.insert(1, '-hide_banner', '-nostats', '-stats_period', '2')
      end
      if (stereo || video_profile) && Gem.win_platform?
        profile = video_profile || @cfg
        memory = profile['bd3d_encoder'] == 'cpu' ? 0 : profile.fetch('bd3d_memory_gb')
        argv = [RbConfig.ruby, File.join(__dir__, 'windows_encode.rb'), memory.to_s, *argv]
      end
      output = ''.b
      last_change = clock
      previous = nil
      status = nil
      Open3.popen2e(*argv, chdir: dir) do |stdin, io, waiter|
        source ? source.start(stdin) : stdin.close
        reader = Thread.new do
          io.binmode
          if lines
            io.each_line(8192) { |line| lines.call(line) }
            next
          end
          loop do
            chunk = io.readpartial(4096)
            data = output + (ffmpeg ? ffmpeg.feed(chunk) : chunk)
            output = data.bytesize > capture ? data.byteslice(-capture, capture) : data
          end
        rescue EOFError
          output << ffmpeg.feed(''.b, final: true) if ffmpeg
        end
        begin
          loop do
            done = waiter.join(0.35)
            reader.join if done
            check!
            marker = yield output.dup.force_encoding('UTF-8').scrub
            last_change = clock if marker != previous
            previous = marker
            break if done
            timeout = @automation.call.fetch('timeout')
            raise Problem, "No progress for #{timeout} seconds" if clock - last_change >= timeout
          end
          status = waiter.value
        ensure
          begin
            Process.kill('KILL', waiter.pid) if waiter.alive?
          rescue Errno::ESRCH
            # The child exited between the check and the signal.
          end
          source&.stop
          reader.join
        end
      end
      ffmpeg.input_errors[:read_failed] = true if source&.failed
      text = output.force_encoding('UTF-8').scrub
      code = status.exitstatus || "signal #{status.termsig}"
      ffmpeg&.write("FFmpeg exit #{code}")
      summary = text.split(/[\r\n]+/).reject(&:empty?).last(4).join(' · ')
      @log.call(summary) unless summary.empty? || quiet
      unless status.success?
        detail = error_text ? error_text.call(text) : summary
        message = "#{program} failed (exit #{code})"
        message += " · #{detail}" unless detail.empty?
        if windows_reader
          # The helper distinguishes a busy first read from a later source
          # failure. Neither one means the destination share disconnected.
          raise DriveNotReady, message if code == 3 && !@disc[:mounted] && File.zero?(@partial)
          raise DiscReadFailed, message if [2, 3].include?(code)
        end
        raise DriveNotReady, message if drive_open_failed?(argv, dir, text)
        raise Problem, message
      end
      text
    end

    # Only a failure to open the input qualifies. In particular, do not
    # restart a rip for a write error, a later audio pass or a NAS checkpoint.
    def drive_open_failed?(argv, dir, text)
      return false if @disc[:mounted] || @disc[:folder]
      if argv.first == @tools[:makemkv]
        # Numeric MakeMKV code for "Unknown device" in all translations.
        text.match?(/^MSG:2024,/) && (!@partial || video_bytes(dir).zero?)
      elsif argv.first == @tools[:dd] && @iso_partial && @disc[:source]
        argv.none? { |arg| arg.match?(/\Askip=[1-9]/) } && text.include?(@disc[:source]) &&
          text.match?(/failed to open|cannot open|not ready|nicht bereit|resource busy/i) &&
          !File.size?(@partial)
      elsif argv.first == @tools[:cue] && File.basename(dir) == 'Pass-1'
        text.match?(/no (?:audio )?(?:disc|CD) in (?:the )?drive|(?:drive|device) (?:is )?not ready/i) &&
          Dir.children(dir).none? { |name| name.match?(/\.wav\z/i) }
      end
    end

    def iso
      size = @disc[:size]
      raise Problem, 'Unknown or invalid disc size' unless size.positive? && (size % 2048).zero?
      @windows_reader = @cfg.fetch('iso_reader') == 'windows'
      reader = @windows_reader ? 'Windows Reader' : 'dd'
      @job_log&.write("ISO reader · #{reader}")
      target = File.join(@dir, Targets.clean(@disc[:label]) + '.iso')
      partial = "#{target}.#{SecureRandom.hex(6)}.partial"
      network = network_destination?
      File.open(partial, 'wx') {} if network || @windows_reader
      @partial = partial
      @iso_partial = true
      if network
        # The first confirmed checkpoint starts the clock after the disc check.
        @progress.call(path: target, phase: 'Imaging')
        actual = network_image(target, size)
      else
        @progress.call(path: target, phase: 'Imaging', percent: 0, bytes: 0)
        actual = image_range(0, size, size)
        finish_output(@partial, target)
      end
      target = @output_path
      if actual < size
        percent = 100.0 * actual / size
        # Even one missing sector on a large disc must remain visible.
        digits = (4..10).find { |n| percent.round(n) < 100 } || 10
        message = format('ISO saved with size difference · %s exit 0 · %d of %d bytes (%.*f%%) · %d bytes short',
                         reader, actual, size, digits, percent, size - actual)
        return { state: 'completed', path: target, bytes: actual, percent: percent, percent_digits: digits,
                 size_warning: true, message: message }
      end
      { state: 'completed', path: target, bytes: size, message: 'ISO completed and size verified' }
    end

    BLOCK = 1_048_576
    CHECKPOINT = 512 * BLOCK
    WINDOWS_ISO_READER = File.join(__dir__, 'windows_iso_reader.rb')
    RETRY_SECONDS = 5
    DISC_CHECKS = 3
    DISC_RECHECK_SECONDS = 5

    def network_destination?
      @dir.start_with?('\\\\')
    end

    def image_command(offset, length, network)
      if @windows_reader
        return [RbConfig.ruby, WINDOWS_ISO_READER, @disc.fetch(:source), @partial, offset.to_s, length.to_s]
      end
      # dd uses a byte count for the final partial MiB and block offsets for seeks.
      args = [@tools.fetch(:dd), "if=#{@disc[:source]}", "of=#{@partial}", "bs=#{BLOCK}", "count=#{length}B", 'status=progress']
      args.concat(["skip=#{offset / BLOCK}", "seek=#{offset / BLOCK}", 'conv=nocreat,fsync']) if network
      args
    end

    def image_range(offset, length, size, network: false)
      args = image_command(offset, length, network)
      output = execute(args, @dir, quiet: network || @windows_reader) do |text|
        written = text.scan(/(\d+) bytes\b/).last&.first
        bytes = (written || @windows_reader) ? offset + written.to_i : File.size?(@partial).to_i
        percent = 100.0 * bytes / size
        @progress.call(bytes: bytes, position: percent, percent: [99.9, percent].min)
        bytes
      end
      expected = offset + length
      @progress.call(phase: 'Verifying size') if expected == size
      verify_image_range(output, offset, expected, size)
    end

    def verify_image_range(output, offset, expected, size)
      actual = File.size(@partial)
      if @windows_reader
        # A progress line is never a checkpoint. Only trust the final record
        # after FlushFileBuffers and require the length seen on disk to agree.
        report = output.match(/^(\d+) bytes (complete|eof)\s*\z/)
        unless report && report[1].to_i == actual - offset && (actual % 2048).zero? &&
               report[2] == (actual == expected ? 'complete' : 'eof')
          raise Problem, 'Windows Reader could not confirm the ISO size after flushing'
        end
      elsif actual < expected
        # A stale NAS length that disagrees with dd still requires a retry.
        reported = output.scan(/(\d+) bytes\b/).last&.first
        raise Problem, "Size mismatch: #{actual} of #{expected} bytes" if reported && reported.to_i != actual - offset
      end
      return actual if actual == expected

      settings = @automation.call
      # Use integer hundredths of a percent. Equality must fail even at
      # fractional settings and the rounded dashboard value never decides.
      threshold = (settings.fetch('iso_min_percent') * 100).round
      if settings['accept_short_iso'] && actual >= offset && actual < expected && actual * 10_000 > size * threshold
        return actual
      end
      raise Problem, "Size mismatch: #{actual} of #{expected} bytes"
    end

    # Only this job owns the random partial. Never infer a resume point from
    # the length of a file left by a different job or an interrupted write.
    def network_image(target, size, chunk: CHECKPOINT)
      offset = attempts = 0
      finished = false
      loop do
        verify_iso_disc!
        length = finished ? 0 : [chunk, size - offset].min
        begin
          unless File.size(@partial).between?(offset, offset + length)
            raise Conflict, 'NAS partial changed outside the current section. Cannot resume safely.'
          end
          if finished
            finish_output(@partial, target)
            return offset
          end
          @progress.call(phase: 'Imaging', bytes: offset, percent: 100.0 * offset / size)
          actual = image_range(offset, length, size, network: true)
          # A full checkpoint above the threshold never ends a copy. After
          # EOF, recheck both the disc and the actual length before publish.
          finished = actual == size || actual < offset + length
          offset = actual
          attempts = 0
        rescue Cancelled, Conflict, DriveNotReady
          raise
        rescue SystemCallError, Problem => e
          limit = @automation.call.fetch('retries')
          raise NetworkCopyFailed, e.message if attempts >= limit
          attempts += 1
          source_error = e.is_a?(DiscReadFailed)
          reason = source_error ? 'Disc read' : 'NAS'
          @log.call("#{e.message} · #{reason} retry #{attempts} of #{limit} in #{RETRY_SECONDS} seconds at #{offset} bytes")
          phase = source_error ? 'Retrying disc read' : 'Reconnecting to NAS'
          @progress.call(phase: phase, bytes: offset, percent: 100.0 * offset / size, speed: 0, eta: nil)
          source_error ? wait_with_cancel(RETRY_SECONDS) : wait_for_share(attempts, e)
        end
      end
    end

    # A busy drive may temporarily fail to identify the disc. Recheck the
    # original identity without restarting the reader or spending a NAS retry.
    def verify_iso_disc!
      1.upto(DISC_CHECKS) do |attempt|
        check!
        matched = @same_disc&.call
        check!
        if matched
          @log.call("Original disc confirmed on check #{attempt}/#{DISC_CHECKS}. Continuing ISO.") if attempt > 1
          return
        end
        break if attempt == DISC_CHECKS
        @log.call("Disc check #{attempt}/#{DISC_CHECKS} failed. Retrying in #{DISC_RECHECK_SECONDS} seconds.")
        @progress.call(phase: "Waiting for disc check #{attempt + 1}/#{DISC_CHECKS}", speed: 0, eta: nil)
        wait_with_cancel(DISC_RECHECK_SECONDS)
      end
      raise Conflict, "Disc missing or changed. Cannot continue ISO. #{DISC_CHECKS} consecutive checks failed."
    end

    def wait_with_cancel(seconds)
      deadline = clock + seconds
      loop do
        check!
        remaining = deadline - clock
        return unless remaining.positive?
        sleep [remaining, 0.25].min
      end
    end

    def wait_for_share(attempt, error)
      started = clock
      loop do
        wait_with_cancel(RETRY_SECONDS)
        raise NetworkCopyFailed, error.message if attempt > @automation.call.fetch('retries')
        begin
          File.open(@partial, 'r+b') {}
          return
        rescue SystemCallError => e
          if clock - started >= @automation.call.fetch('timeout')
            raise NetworkCopyFailed, "Cannot reconnect to NAS: #{e.message}"
          end
        end
      end
    end

    def create_work_directory(prefix)
      path = File.join(@dir, "#{prefix}-#{@disc[:letter]}-#{SecureRandom.hex(6)}.partial")
      Dir.mkdir(path)
      @partial = path
    end

    def publish(source, target)
      check!
      Output.move(source, target)
    end

    def finish_output(source, target)
      name = @final_name&.call
      check!
      target = Output.with_name(target, name) if name
      yield target.split(%r{[/\\]}).last if block_given?
      check!
      @output_path = Output.move_free(source, target, Output.suffix(@cfg, @disc))
    end
  end

  class CueSheet
    attr_reader :tracks, :artist, :album, :first_index, :date, :genre

    def initialize(text)
      @tracks = []
      text.each_line do |line|
        case line.strip
        when /\AREM DATE "?(\d{4}(?:-\d{2}){0,2})"?\z/
          @date = Regexp.last_match(1)
        when /\AREM GENRE "?([^"]+)"?\z/
          @genre = Regexp.last_match(1)
        when /\AISRC ([A-Z0-9]{12})\z/i
          @tracks.last[:isrc] = Regexp.last_match(1) if @tracks.any?
        when /\ATRACK (\d+) AUDIO\z/
          @tracks << { number: format('%02d', Regexp.last_match(1).to_i) }
        when /\ATITLE "(.*)"\z/
          value = Regexp.last_match(1)
          next if value.strip.empty?
          @tracks.empty? ? @album = value : @tracks.last[:title] = value
        when /\APERFORMER "(.*)"\z/
          value = Regexp.last_match(1)
          next if value.strip.empty?
          @tracks.empty? ? @artist = value : @tracks.last[:artist] = value
        when /\AINDEX 01 (\d+):(\d+):(\d+)\z/
          m, s, f = Regexp.last_match.captures.map(&:to_i)
          raise Problem, 'Invalid CUE index' if @tracks.empty? || s >= 60 || f >= 75
          @tracks.last[:frame] = (m * 60 + s) * 75 + f
        end
      end
      if @tracks.empty? || @tracks.any? { |t| !t[:frame] } || @tracks.each_cons(2).any? { |a, b| a[:frame] >= b[:frame] }
        raise Problem, 'Missing or invalid CUE track boundaries'
      end
      # A mixed-mode disc may have a leading data track absent from the WAV.
      @first_index = @tracks.first[:frame]
      @tracks.each { |t| t[:frame] -= @first_index }
    end
  end
end
