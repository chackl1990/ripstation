# frozen_string_literal: true

require_relative 'release'
require_relative 'ruby_installer'

module RipStation
  # The watcher schedules checks and the final handoff. Network and hashing
  # always run on a worker, never under a station or HTTP request lock.
  class Updates
    DAY = 24 * 60 * 60

    def initialize(station, home, github: Release.new(home), runtime: RubyInstallerUpdate.new(home),
                   launched: ENV['RIPSTATION_LAUNCHED'] == '1')
      @station, @github = station, github
      @runtime = runtime
      @enabled = launched && !station.demo
      @tmp = File.join(home, 'tmp')
      @history_file = File.join(home, 'data', 'updates.json')
      @result_file = File.join(@tmp, 'update-result.json')
      @zip = File.join(@tmp, 'update.zip')
      @request = File.join(@tmp, 'release.json')
      @lock = Mutex.new
      @phase, @checks, @revision = 'idle', {}, 0
      @boot = SecureRandom.hex(8)
      @history = []
      if File.file?(@history_file)
        entries = JSON.parse(File.binread(@history_file))
        @history = entries.take(25) if entries.is_a?(Array)
      end
    rescue JSON::ParserError, SystemCallError => e
      station.journal.log("Cannot read update history. #{e.message}", nil, 'warning')
    end

    def summary
      @lock.synchronize do
        source = automatic_source
        choice = @checks.dig(source, :items)&.first
        { boot: @boot, revision: @revision, phase: @phase, source: @source, target: @target&.fetch(:tag),
          available: choice&.dig(:newer) && choice[:tag], channel: source }
      end
    end

    def details
      @lock.synchronize do
        { enabled: @enabled, installed: @github.installed, checks: @checks.dup, history: @history.dup,
          ruby: RUBY_VERSION, ruby_updates: @enabled && @runtime.supported?,
          error: @error, phase: @phase, revision: @revision, source: @source, target: @target&.fetch(:tag) }
      end
    end

    # Hand a verified app ZIP or a tested runtime to the launcher only when idle.
    def tick(now = Time.now)
      return false unless @enabled
      @lock.synchronize do
        consume_result if File.file?(@result_file)
        if @phase == 'waiting'
          if @source == 'main' && (!@verified_at || now - @verified_at > 60) && @station.update_idle?
            start_worker('verifying') { verify_target }
            return false
          end
          ready = @station.commit_update do |resume|
            request = @target.slice(:ref, :digest).merge(resume: resume)
            request[:ruby_id] = @ruby_id if @source == 'ruby'
            write_json(@request, request)
          end
          return false unless ready
          transition('installing')
          return true
        end
        channel = automatic_source
        if channel != @channel
          @channel = channel
          @due = nil
        end
        if channel && @phase == 'idle' && (!@due || now >= @due)
          @due = now + DAY
          start_check(channel)
        end
        false
      rescue StandardError => e
        failed(e)
        false
      end
    end

    def check(source)
      @lock.synchronize do
        ensure_idle!
        raise Problem, 'Choose an update source' unless Release::SOURCES.include?(source) || source == 'ruby'
        @error = nil
        start_check(source)
      end
    end

    def prepare(token)
      @lock.synchronize do
        ensure_idle!
        found = @checks.values.flat_map { |check| check[:items] }.find { |item| item[:token] == token }
        raise Problem, 'Check for updates again before installing' unless found && !found[:current] && found[:digest]
        if found[:source] == 'ruby' && !@runtime.supported?
          raise Problem, 'Run stop.bat and start.bat once to load the updated Windows launcher.'
        end
        @station.reserve_update
        @source, @target, @error = found[:source], found, nil
        start_worker('downloading') do
          if @source == 'ruby'
            @ruby_id = @runtime.stage(@target)
          else
            validate_selection
            @github.download(@target, @zip)
            raise Problem, 'Update ZIP failed SHA-256 verification' unless Digest::SHA256.file(@zip).hexdigest == @target[:digest]
          end
          @lock.synchronize do
            # main can move while the ZIP downloads or while a rip finishes.
            @verified_at = nil
            record("Verified #{@target[:tag]}. Waiting for an idle station.")
            transition('waiting')
          end
        end
      end
    end

    def cancel
      @lock.synchronize do
        raise Problem, 'No update is waiting' unless @phase == 'waiting'
        record("Cancelled update to #{@target[:tag]}")
        reset
      end
    end

    def stop
      @worker&.join
    end

    private

    def automatic_source
      cfg = @station.settings.current
      cfg['update_source'] if cfg['update_mode'] == 'notify'
    end

    def ensure_idle!
      raise Problem, 'Use the Windows launcher to check for updates' unless @enabled
      raise Problem, 'An update operation is already in progress' unless @phase == 'idle'
    end

    def transition(phase)
      @phase = phase
      @revision += 1
    end

    def start_worker(phase, &task)
      transition(phase)
      @worker = Thread.new do
        task.call
      rescue StandardError => e
        @lock.synchronize { failed(e) }
      end
    end

    def start_check(source)
      @source = source
      start_worker('checking') do
        candidates = source == 'ruby' ? [@runtime.lookup] : @github.lookup(source)
        items = candidates.filter_map do |entry|
          next if source == 'custom' && !entry[:digest]
          entry.merge(source: source, token: SecureRandom.hex(16))
        end
        raise Problem, 'No published releases with a verified RipStation.zip found.' if items.empty?
        @lock.synchronize do
          @checks[source] = { time: Time.now.iso8601, items: items }
          record(source == 'custom' ? "Found #{items.size} packaged releases" : "Checked #{source} · #{items.first[:tag]}")
          transition('idle')
        end
      end
    end

    def validate_selection
      match = @github.lookup(@source).find { |entry| entry[:ref] == @target[:ref] }
      unless match && match[:digest] == @target[:digest]
        raise Problem, 'The selected build changed. Check for updates again.'
      end
    end

    def verify_target
      validate_selection
      @lock.synchronize do
        @verified_at = Time.now
        transition('waiting')
      end
    end

    def failed(error)
      message = "#{@source || 'Update'} · #{error.message}"[0, 400]
      if @phase == 'checking'
        @checks[@source] = { time: Time.now.iso8601, items: [], error: message }
      else
        @error = message
      end
      record(message, 'error')
      reset
    end

    def reset
      if @target
        @station.cancel_update
        @target = nil
        @runtime.discard(@ruby_id) if @ruby_id
        @ruby_id = nil
        FileUtils.rm_f([@zip, @request])
      end
      transition('idle')
    end

    def consume_result
      result = JSON.parse(File.binread(@result_file))
      File.delete(@result_file)
      @error = result['message'] unless result['ok']
      record(result.fetch('message'), result['ok'] ? 'success' : 'error')
      @revision += 1
    rescue JSON::ParserError, KeyError, SystemCallError => e
      FileUtils.rm_f(@result_file)
      record("Could not read the launcher result. #{e.message}", 'error')
    end

    def record(message, level = 'info')
      @history.unshift(time: Time.now.iso8601, message: message, level: level)
      @history = @history.take(25)
      @station.journal.log("Updates · #{message}", nil, level)
      write_json(@history_file, @history)
    rescue SystemCallError => e
      warn "Cannot save update history. #{e.message}"
    end

    def write_json(path, data)
      File.binwrite(path + '.new', JSON.generate(data))
      File.rename(path + '.new', path)
    end
  end
end
