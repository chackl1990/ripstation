# frozen_string_literal: true

require_relative 'audio_pass'
require_relative 'audio_report'
require_relative 'audio_speed'
require_relative 'audio_tracks'

module RipStation
  module Audio
    include AudioTracks

    def audio
      create_work_directory('Audio')
      if @cfg['audio_metadata']
        @album_lookup ||= AlbumLookup.new
        toc = MusicBrainz.from_toc(@disc[:audio_toc])
        @album_lookup.start(*toc) if toc
      end
      @progress.call(phase: 'Reading audio')
      @audio_report = AudioReport.new(@disc[:letter], @cfg['audio_always'], @disc[:model])
      method = @cfg.fetch('audio_speed_methods').fetch(@disc[:letter], 'auto')
      @speed_control = AudioSpeed.new(@audio_drive, @disc[:letter], method)
      @pass_limit = @cfg.fetch('audio_passes')
      @profile = @cfg.fetch('audio_speeds').fetch(@disc[:letter], AUDIO_SEQUENCE)
      @audio_warning = false
      passes = []
      begin
        first = read_audio_pass(1, nil)
        # Reconcile the initial Windows TOC with the actual audio session.
        @album_lookup&.start(first.music_id, first.sheet.tracks.size)
        passes << first
        @audio_report.album(first.sheet)
        unless @cfg['audio_always']
          checked = check_wave(first.wave, first.layout, first.ar, false)
          if verified_audio?(checked) && first.errors.zero? && !checked.values_at(:ar, :ctdb).include?('No match')
            return save_audio(first, first.wave, checked, 'Single read')
          end
          @audio_report.section('Initial check', check_details(checked))
        end
        # Use the configured odd count even when the first three match.
        2.upto(@pass_limit) do |index|
          current = read_audio_pass(index, first)
          raise Conflict, 'Disc layout, read offset or sample count changed' unless current.signature == first.signature
          passes << current
        end
      ensure
        failure = @speed_control.restore
        @log.call("Could not restore drive speed · #{failure}") if failure
      end
      combined = combine_audio(passes)
      # Never substitute the AccurateRip verdict of an input for this WAV.
      checked = check_wave(combined, first.layout, 'Unavailable', true)
      checked = select_audio_wave(first.sheet, combined, checked) if checked[:repaired]
      save_audio(first, combined, checked, "Bit majority across #{passes.size} reads")
    rescue StandardError => e
      if @audio_report
        @audio_report.finish('Audio job interrupted', 'Reason' => e.message)
        @progress.call(audio_report: @audio_report.snapshot, read_speed: nil, speed_request: nil)
      end
      raise
    ensure
      @album_lookup&.finish
    end

    def audio_disc!
      check!
      raise Conflict, 'Audio CD missing or changed' if @same_disc && !@same_disc.call
    end

    def refresh_audio_cache(first)
      return 'Not supported' unless @audio_drive&.respond_to?(:refresh_audio_cache)
      @progress.call(phase: 'Refreshing drive cache', speed: 0, eta: nil, read_speed: nil, speed_request: nil)
      @audio_drive.refresh_audio_cache(@disc[:letter], first.first_sector,
                                       first.wave.bytes / AudioWave::SECTOR) { check! }
    rescue Cancelled
      raise
    rescue Problem, SystemCallError
      'Drive did not accept the cache read'
    end

    def read_audio_pass(index, first)
      audio_disc!
      cache = refresh_audio_cache(first) if first
      speed = index == 1 ? 0 : @profile[(index - 2) % @profile.length]
      requested = index == 1 ? 'Maximum' : speed.zero? ? 'Auto' : "#{speed}×"
      @speed_control.request(speed)
      check!
      dir = File.join(@partial, "Pass-#{index}")
      Dir.mkdir(dir)
      # Burst alone can still use C2 pointers to request extra reads.
      mode = @cfg['audio_always'] ? %w[-B -C 0] : %w[-S]
      phase = "Reading pass #{index} of #{@pass_limit} · #{@cfg['audio_always'] ? 'Burst' : 'Secure'}"
      request = { target: requested, command: @speed_control.command, response: @speed_control.response }
      # Each requested speed has its own measured rate. A secure first read
      # may be sufficient, so the remaining pass count is not yet known.
      later = ((index + 1)..@pass_limit).map { |i| @profile[(i - 2) % @profile.length] }
      work = later.tally.to_h { |target, count| [[:audio_read, target], count * 100] }
      timing = { kind: [:audio_read, speed], total: 100, later: work, partial: !first && !@cfg['audio_always'] }
      @progress.call(phase: phase, read_speed: nil, speed_request: request, audio_report: @audio_report.snapshot,
                     percent: 75.0 * (index - 1) / @pass_limit, bytes: 0, timing: timing, position: 0)
      mode_label = 'Progress'
      preview = nil
      text = execute([@tools[:cue], *mode, '-D', "#{@disc[:letter]}:"], dir, quiet: true) do |tail|
        line = tail.scan(/(Progress|Retry \d+)\s*:\s*(\d+)%[; ]+\s*([\d.,]+)x/).last
        files = Dir.children(dir)
        if !first && !preview
          preview = AudioPass.preview_sheet(dir, files)
          @progress.call(display_title: preview.album) if preview&.album
        end
        bytes = files.grep(/\.wav\z/i).sum { |f| File.size?(File.join(dir, f)).to_i }
        if line
          label, done, rate = line
          if label != mode_label
            mode_label = label
            retrying = label != 'Progress'
            @progress.call(phase: retrying ? "#{phase} · #{label}" : phase,
                           timing: retrying ? { total: 100, partial: true } : timing)
          end
          position = [done.to_i, 100].min
          # On a slow drive a whole percent can take longer than a sampling
          # interval. Use the first WAV's PCM length for sub-percent detail
          # when file growth agrees with CUETools (some files are preallocated).
          if first && label == 'Progress'
            fraction = 100.0 * (bytes - first.wave.offset) / first.wave.bytes
            position = fraction if fraction < 100 && fraction.between?(position, position + 1)
          end
          percent = 75.0 * (index - 1 + position / 100.0) / @pass_limit
          @progress.call(percent: percent, bytes: bytes, position: position, read_speed: rate.tr(',', '.') + '×')
        end
        [bytes, tail.byteslice(-120, 120)]
      end
      pass = AudioPass.new(dir, text)
      @progress.call(display_title: pass.sheet.album) if !first && pass.sheet.album && pass.sheet.album != preview&.album
      @audio_report.logs << pass.log
      warning = @speed_control.assess(pass.speed.to_f)
      if warning
        @log.call("Read #{index} · Requested #{requested} · #{@speed_control.response} · Average #{pass.speed} · #{warning}")
      end
      @audio_report.section("Read #{index}", 'Requested speed' => requested, 'Drive response' => @speed_control.response,
                            'Average speed' => pass.speed, 'Speed check' => warning,
                            'Cache' => cache, 'Failed sectors' => pass.errors,
                            'AccurateRip' => pass.ar)
      @progress.call(audio_report: @audio_report.snapshot, ar: pass.ar, read_speed: pass.speed,
                     percent: 75.0 * index / @pass_limit, position: 100)
      audio_disc!
      pass
    end

    def combine_audio(passes)
      phase = 'Comparing audio and building WAV'
      @progress.call(phase: phase, percent: 75, read_speed: nil, speed_request: nil, ar: 'Pending', ctdb: 'Pending',
                     position: 0, timing: { total: passes.first.wave.bytes, partial: true })
      last = -1
      combined, differences, @comparison = AudioWave.combine(passes.map(&:wave), passes.first.sheet.tracks,
                                                             File.join(@partial, 'Combined.wav')) do |position, bytes|
        check!
        progress = position * 1000 / bytes
        if progress != last
          @progress.call(percent: 75 + progress * 0.01, position: position)
          last = progress
        end
      end
      @audio_warning = differences.any? || passes.any? { |pass| pass.errors.positive? }
      @audio_report.section('Bit comparison', 'Complete reads' => passes.size,
                            'Differing bit positions' => @comparison[:differing],
                            'Differing samples' => @comparison[:differing_samples],
                            'Bits changed vs read 1' => @comparison[:changed],
                            'Samples changed vs read 1' => @comparison[:changed_samples],
                            'Tracks with differences' => differences.size)
      if differences.any?
        rows = differences.to_h { |number, count| ["Track #{number}", "#{count} differing bit positions"] }
        @audio_report.section('Affected tracks', rows)
      end
      combined
    end

    def select_audio_wave(sheet, wave, result)
      @progress.call(phase: 'Comparing both WAV versions', position: 0, timing: { total: wave.bytes, partial: true })
      differences = AudioWave.compare(wave, result.fetch(:output), sheet.tracks) do |position|
        check!
        @progress.call(position: position)
      end
      @progress.call(position: wave.bytes)
      return result.except(:output, :repaired, :samples) if differences.empty?
      before = { ar: result.fetch(:before_ar), ctdb: 'No match' }
      @audio_report.section('Bit majority WAV', check_details(before))
      @audio_report.section('CTDB candidate', check_details(result).merge('Bits changed vs majority' => differences.values.sum))
      @audio_report.section('CTDB changes per track', differences.to_h { |n, count| ["Track #{n}", "#{count} changed bits"] })
      @audio_report.finish('Choose which WAV to encode', 'Status' => 'Waiting for your decision')
      @progress.call(audio_report: @audio_report.snapshot, ar: before[:ar], ctdb: 'Repair available')
      raise Problem, 'Operator choice required' unless @choose_audio
      comparison = @comparison.merge(samples: result.fetch(:samples), bits: differences.values.sum,
                                     majority_ar: before[:ar], repaired_ar: result[:ar])
      choice = @choose_audio.call(comparison)
      raise Cancelled, 'Audio choice cancelled' unless %w[majority ctdb].include?(choice)
      @audio_warning = true
      selected = choice == 'ctdb' ? result : before
      selected.merge(choice: choice == 'ctdb' ? 'CTDB repair' : 'Bit majority')
    end

    def check_wave(wave, layout, initial_ar, allow_repair)
      @progress.call(phase: 'Checking WAV with CUETools', read_speed: nil, speed_request: nil, speed: 0, eta: nil,
                     ar: initial_ar, ctdb: 'Checking', audio_report: @audio_report.snapshot)
      check!
      result = verify_audio(wave, layout, allow_repair)
      result[:ar] = initial_ar if result[:ar] == 'Unavailable' && !result[:repaired]
      result
    rescue Cancelled
      raise
    rescue Problem, JSON::ParserError, KeyError, SystemCallError => e
      @log.call("Audio verification unavailable · #{e.message}")
      { ar: initial_ar, ctdb: 'Unavailable', note: 'CUETools could not complete this check' }
    end

    def verify_audio(wave, layout, allow_repair)
      return { ar: 'Unavailable', ctdb: 'Unavailable' } unless Gem.win_platform? && layout
      powershell = File.join(ENV.fetch('SystemRoot'), 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe')
      repaired = File.join(File.dirname(wave.path), 'CTDB-repaired.wav')
      args = [powershell, '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
              '-File', File.join(__dir__, 'audio_verify.ps1'), '-Libraries', File.dirname(@tools[:cue]),
              '-Wave', wave.path, '-Layout', "toc:#{layout}", '-Offset', wave.offset.to_s, '-Bytes', wave.bytes.to_s,
              '-Repaired', repaired]
      args << '-Repair' if allow_repair
      measuring = nil
      text = execute(args, __dir__, quiet: true) do |tail|
        # Contacting the databases can take a while. Start timing the PCM
        # scan only once CUETools has reported actual verification progress.
        phase = tail.scan(/^(Repairing WAV|Checking repaired WAV)\r?$/).last&.first
        scan = phase ? tail.rpartition(phase).last : tail
        percent = scan.scan(/^PCM (\d+)\r?$/).last&.first
        if percent
          label = phase || 'Checking WAV with CUETools'
          @progress.call(phase: label, timing: { total: 100, partial: true }) if measuring != label
          measuring = label
          @progress.call(position: percent.to_i)
        elsif phase
          @progress.call(phase: phase)
        end
        tail.bytesize
      end
      json = text[/^RESULT (\{.*\})\r?$/, 1]
      raise Problem, 'No CUETools verification result' unless json
      result = JSON.parse(json, symbolize_names: true)
      result.fetch(:ar)
      result.fetch(:ctdb)
      if result[:repaired]
        fixed = AudioWave.new(repaired)
        raise Problem, 'Rejected unverified repair' unless result[:ctdb] == 'Verified' && fixed.bytes == wave.bytes
        result[:output] = fixed
      end
      result
    end

    def verified_audio?(result)
      result[:ar] == 'Verified' || result[:ctdb] == 'Verified'
    end

    def check_details(result)
      { 'AccurateRip' => result[:ar], 'CTDB' => result[:ctdb],
        'CTDB repair' => result[:repaired] ? "#{result[:samples]} samples repaired and rechecked" : 'None',
        'Selected by user' => result[:choice], 'Note' => result[:note] }.compact
    end

    def save_audio(first, wave, result, source)
      verified = verified_audio?(result)
      @audio_warning ||= !verified || result[:repaired] || result[:ar] == 'No match' ||
                         !['Verified', 'Unavailable', 'Not found'].include?(result[:ctdb])
      summary = if result[:repaired]
                  'Repaired and verified by CTDB'
                elsif verified
                  'Final WAV verified by ' + [result[:ar] == 'Verified' ? 'AccurateRip' : nil,
                                             result[:ctdb] == 'Verified' ? 'CTDB' : nil].compact.join(' and ')
                else
                  'Majority WAV saved without external confirmation'
                end
      source = "CTDB repair of #{source.downcase}" if result[:repaired]
      @audio_report.finish(summary, { 'Source' => source }.merge(check_details(result)))
      @progress.call(audio_report: @audio_report.snapshot, ar: result[:ar], ctdb: result[:ctdb], percent: 90)
      encode_audio(first, result.fetch(:output, wave).path)
    end
  end
end
