# frozen_string_literal: true

require 'time'

module RipStation
  # Windows cannot replace a log held open by Start-Process. Open it for
  # each write so the running station can restore and prune its own logs.
  class RuntimeLog
    LOCK = Mutex.new
    NAMES = %w[launcher.log startup.log stdout.log].freeze

    # One ordered stream for this process only. Never read old or imported
    # logs into the console, and never write a third copy to disk.
    class Console
      MAX_BYTES = 2 * 1024 * 1024
      MAX_LINES = 10_000
      attr_reader :started

      def initialize
        @started = Time.now.iso8601(6)
        @lines = []
        @bytes = @revision = @first = 0
      end

      # Writers hold RuntimeLog::LOCK, including across both output channels.
      def record(time, channel, line)
        text = "#{time.iso8601(3)} [#{channel}] #{line.chomp}"
        text = text.byteslice(0, MAX_BYTES - 4).scrub('') + '…' if text.bytesize > MAX_BYTES
        @lines << [time, text]
        @revision += 1
        @bytes += text.bytesize
        discard while @lines.size > MAX_LINES || @bytes > MAX_BYTES
      end

      def snapshot(known)
        LOCK.synchronize do
          cursor = "#{@started}/#{@revision}"
          return { cursor: cursor } if known == cursor
          { cursor: cursor, first: @first, text: @lines.map(&:last).join("\n") }
        end
      end

      def purge(scope)
        LOCK.synchronize do
          cutoff = Time.now - 86_400 if scope == 'older_24h'
          discard while @lines.any? && (!cutoff || @lines.first.first < cutoff)
          @revision += 1
        end
      end

      private

      def discard
        @bytes -= @lines.shift.last.bytesize
        @first += 1
      end
    end

    def initialize(path, fallback, console: nil, channel: 'stdout')
      @path, @fallback = path, fallback
      @console, @channel = console, channel
    end

    def write(*parts)
      text = parts.join.encode('UTF-8', invalid: :replace, undef: :replace)
      LOCK.synchronize do
        now = Time.now
        text.each_line { |line| @console.record(now, @channel, line) } if @console
        if @path
          File.open(@path, 'ab') do |file|
            text.each_line { |line| file.puts("#{now.iso8601} #{line}") }
          end
        else
          @fallback.write(*parts)
        end
      end
      text.bytesize
    rescue SystemCallError
      raise unless @path
      @fallback.write(*parts)
    end

    def <<(text)
      write(text)
      self
    end

    def flush
      @fallback.flush unless @path
      self
    end

    def sync = @path ? true : @fallback.sync
    def tty? = !@path && @fallback.tty?
  end
end
