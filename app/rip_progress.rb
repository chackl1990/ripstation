# frozen_string_literal: true

module RipStation
  # One instance per copy attempt, shared by the drive and queue snapshots.
  # A producer may give a step's own position/total (frames, bytes, PCM time,
  # etc.) independently of the percentage allocated to it on the progress bar.
  class RipProgress
    INTERVAL = 10
    WINDOW = 300
    STALL = 3 * INTERVAL

    def initialize
      @rates = {}
      @samples = []
      @step = {}
      @total = 100
    end

    # Consume internal measurement fields before the update enters drive state.
    def update(values, now)
      timing = values.delete(:timing)
      if timing || (values[:phase] && @phase != values[:phase])
        @phase = values[:phase]
        @step = timing || {}
        @total = @step.fetch(:total, 100)
        restart
      end
      if (later = values.delete(:remaining_work))
        @step[:later] = later
        estimate(@last, now) if @last && @last < @total && !@samples.empty?
      end
      position = values.delete(:position)
      position ||= values[:percent] unless @step.key?(:total)
      measure(position.to_f.clamp(0, @total), now) if position
      update_speed(values[:bytes], now) if values[:bytes]
    end

    # Called on every GUI poll. Reading the estimate never adds samples.
    def snapshot(now)
      moving = @moved_at && now - @moved_at < STALL
      eta = [(@finish - now).ceil, 1].max if moving && @finish
      { eta: eta, eta_step: !!(eta && @step_only), speed: moving ? @speed.to_i : 0 }
    end

    private

    def restart
      @samples.clear
      @last_at = @moved_at = @last = @finish = @speed = @byte_start = nil
    end

    def measure(position, now)
      if position == @last
        # A tick can land between two FFmpeg reports. Use the latest value
        # once, but never let repeated callbacks conceal a stalled source.
        return if now < @next_at || position == @boundary || now - @moved_at >= STALL
      else
        restart if @last && (position < @last || now - @moved_at >= STALL)
        @moved_at = now
      end
      if @last.nil?
        @next_at = now + INTERVAL
        @boundary = position
      elsif now >= @next_at
        # Progress callbacks arrive at irregular times and sometimes report
        # whole percentages. Interpolate at fixed ten-second boundaries.
        while @next_at <= now
          point = @last + (position - @last) * (@next_at - @last_at) / (now - @last_at)
          @samples << (point - @boundary) / INTERVAL
          @samples.shift if @samples.size > WINDOW / INTERVAL
          @boundary = point
          @next_at += INTERVAL
        end
        estimate(position, now)
      end
      @last_at = now
      @last = position
      @finish = nil if position >= @total
    end

    def estimate(position, now)
      # Linear weights 1..n, newest interval last. Do not mix the speeds
      # of different steps, even if they write to the same destination.
      weight = @samples.size * (@samples.size + 1) / 2
      rate = @samples.each_with_index.sum { |value, i| value * (i + 1) } / weight
      return unless rate.positive?
      @rates[@step[:kind]] = rate if @step[:kind]
      seconds = (@total - position) / rate
      later = @step.fetch(:later, {})
      @step_only = @step[:partial] || later.any? { |kind, units| units.positive? && !@rates[kind] }
      unless @step_only
        later.each { |kind, units| seconds += units.fdiv(@rates.fetch(kind)) if units.positive? }
      end
      @finish = now + seconds
    end

    # Keep the live MB/s display independent of the estimate. Encoded file
    # size can fluctuate dramatically even at constant frames per second.
    def update_speed(bytes, now)
      if !@byte_start || bytes < @byte_start
        @byte_start, @byte_at = bytes, now
        @speed = 0
      elsif now - @byte_at >= 1
        @speed = ((bytes - @byte_start) / (now - @byte_at)).round
        @byte_start, @byte_at = bytes, now if now - @byte_at >= INTERVAL
      end
    end
  end
end
