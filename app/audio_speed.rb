# frozen_string_literal: true

module RipStation
  # One controller per extraction attempt. A drive's response must never
  # change the command sent to another drive or persist across discs.
  class AudioSpeed
    COMMANDS = { 'standard' => 'SET CD SPEED', 'streaming' => 'SET STREAMING' }.freeze
    attr_reader :response, :command

    def initialize(drive, letter, method)
      @drive, @letter = drive, letter
      @automatic = method == 'auto'
      @preferred = @automatic ? 'standard' : method
    end

    def request(speed)
      @target = speed
      @command = nil
      @response = 'Speed control unavailable'
      return unless @drive&.respond_to?(:audio_speed)

      # Use the same command that installed the last limit to release it.
      restoring = speed.zero? && !@limited_by.nil?
      first = restoring ? @limited_by : @preferred
      methods = [first]
      methods |= COMMANDS.keys if @automatic || restoring
      attempts = []
      methods.each do |method|
        name = COMMANDS.fetch(method)
        error = @drive.audio_speed(@letter, speed, method, restore: restoring)
        if error.nil?
          attempts << "#{name} accepted"
          @command = name
          @limited_by = speed.positive? ? method : nil
          @preferred = method if @automatic && speed.positive?
          break
        end
        attempts << "#{name} failed (Windows #{error})"
        # A missing disc or disconnected device cannot use the other command.
        break if [5, 21, 1112, 1167].include?(error)
      end
      @response = attempts.join(' · ')
    rescue Problem, SystemCallError => e
      @response = "Speed request unavailable · #{e.message}"
    end

    def assess(average)
      return 'No speed command succeeded' unless @command
      return if @target.zero?
      # CUETools measures extraction throughput, including secure re-reads.
      # A low average cannot confirm RPM. Only a clear overshoot is evidence
      # that the cap was ineffective. Never change speed during a read.
      return if average <= @target * 1.20
      @preferred = 'streaming' if @automatic && @limited_by == 'standard'
      'Average more than 20% above the requested limit'
    end

    def restore
      return unless @limited_by
      request(0)
      @response unless @command
    end
  end
end
