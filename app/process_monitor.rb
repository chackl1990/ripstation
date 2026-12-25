# frozen_string_literal: true

require_relative 'process_config'

module RipStation
  # Only this worker interacts with the programs. The station can save a new
  # desired state without blocking drive jobs or waiting for a window to close.
  class ProcessMonitor
    INTERVAL = 5
    BACKOFF = 60

    def initialize(driver, demo: false, &warn)
      @driver, @demo, @warn = driver, demo, warn
      @updates = Queue.new
      @previous, @retries, @closing, @status = {}, {}, {}, {}
    end

    def paths
      return Demo::PROCESSES if @demo
      return unless @driver
      @driver.snapshot.keys.uniq(&:downcase).sort_by(&:downcase)
    rescue Problem, SystemCallError
      nil
    end

    def start(entries)
      return unless @driver
      @worker = Thread.new do
        loop do
          check(entries)
          next_check = [clock + INTERVAL, *@closing.values.map(&:first)].min
          update = @updates.pop(timeout: [next_check - clock, 0].max)
          break if update == :stop
          entries = update if update
        end
      end
    end

    def update(entries)
      @updates << entries if @worker
    end

    def stop
      return unless @worker
      @updates << :stop
      @worker.join
    end

    def status(entries)
      current = @status
      entries.filter_map do |entry|
        next unless entry['enabled']
        path = entry['path']
        info = @demo ? { running: entry['on'] } : current[path.downcase]
        { path: path, on: entry['on'], running: nil }.merge(info || {})
      end
    end

    def check(entries)
      by_path = entries.to_h { |entry| [entry['path'].downcase, entry] }
      @retries.delete_if { |key, _| by_path[key] != @previous[key] }
      @closing.delete_if { |key, _| !by_path.key?(key) || wanted?(by_path[key]) }
      needed = by_path.select do |key, entry|
        entry['enabled'] || @previous.dig(key, 'enabled') || @closing.key?(key)
      end
      live = {}
      unless needed.empty?
        @driver.snapshot.each { |path, ids| (live[path.downcase] ||= []).concat(ids) }
      end
      @status = needed.to_h do |key, entry|
        [key, reconcile(key, entry, live.fetch(key, []))]
      end
      @previous = by_path
    rescue StandardError => e
      # An unreadable process list is not proof that a program has stopped.
      @status = by_path.to_h do |key, _|
        [key, { message: "Process check unavailable (#{e.class})" }]
      end
      @closing.each_value { |pending| pending[0] = clock + INTERVAL if pending[0] <= clock }
    end

    private

    def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)

    def wanted?(entry)
      entry && entry['enabled'] && entry['on']
    end

    def reconcile(key, entry, ids)
      path = entry['path']
      unless wanted?(entry)
        if ids.empty?
          @closing.delete(key)
        elsif (pending = @closing[key])
          if clock >= pending.first
            @closing.delete(key)
            remaining = ids & pending.last
            @driver.close(path, remaining, force: true) unless remaining.empty?
          end
        elsif wanted?(@previous[key]) || (@previous.dig(key, 'enabled') && !entry['enabled'])
          @driver.close(path, ids, force: false)
          @closing[key] = [clock + INTERVAL, ids]
        end
        return { running: !ids.empty?, message: @closing[key] ? 'Closing' : nil }
      end

      unless ids.empty?
        @retries.delete(key)
        return { running: true }
      end

      retry_state = @retries[key] ||= { attempts: 0, after: 0 }
      retry_state[:warned] ||= @warn.call("#{path.split('\\').last} is missing. Restarting it while the rip continues.")
      now = clock
      if now >= retry_state[:after]
        retry_state[:attempts] += 1
        delay = retry_state[:attempts] == 3 ? BACKOFF : INTERVAL
        retry_state[:after] = now + delay
        retry_state[:attempts] = 0 if delay == BACKOFF
        begin
          @driver.launch(path, entry['arguments'])
          retry_state[:message] = 'Starting'
        rescue Problem, SystemCallError => e
          retry_state[:message] = e.message
        end
      end
      wait = (retry_state[:after] - now).ceil
      { running: false, message: "#{retry_state[:message]} · Retry in #{wait}s if still missing" }
    rescue StandardError => e
      message = e.is_a?(Problem) ? e.message : "Process control failed (#{e.class})"
      @warn.call("#{path.split('\\').last} · #{message}", true)
      { running: nil, message: message }
    end
  end
end
