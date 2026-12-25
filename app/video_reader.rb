# frozen_string_literal: true

require 'open3'
require_relative 'packet_window'

module RipStation
  # Only the source process is replaceable. One demuxer sees a continuous
  # transport stream, including packets split across a read failure.
  class VideoReader
    BLOCK = 32 * 6144 # aligned Blu-ray units
    MAX_PREROLL = 32 * 1024 * 1024
    attr_reader :position, :phase, :failed, :window

    def initialize(ffmpeg, input, size, log, diagnostics, retries, same_disc, pids: [], speed: nil)
      @pids, @speed = pids, speed
      @ffmpeg, @input, @size = ffmpeg, input, size
      @log, @diagnostics, @retries, @same_disc = log, diagnostics, retries, same_disc
    end

    def start(pipe)
      @position = 0
      @last = @partial = ''.b
      @stopping = @failed = false
      @phase = nil
      @thread = Thread.new do
        transfer(pipe.binmode)
        @window&.finish(pipe) unless @stopping
      rescue Errno::EPIPE
        # The consumer reached its time limit or stopped. Its status decides.
      rescue StandardError => e
        failure(e.message)
      ensure
        pipe.close
      end
    end

    def stop
      @stopping = true
      terminate(@retry_child)
      terminate(@child)
      @thread&.join
    end

    private

    def failure(reason)
      return if @stopping
      @failed = true
      @log.call("Input stopped at byte #{@position} of #{@size} · #{reason}")
    end

    def transfer(pipe)
      attempt = 0
      loop do
        return if @stopping
        status = read_source(pipe)
        return if @stopping || @failed
        if @position >= @size
          failure("Reader exit #{status.exitstatus}") unless status.success?
          return
        end
        limit = @retries.call
        return failure('Input ended early') if attempt >= limit
        attempt += 1
        @phase = "Retrying 2D input #{attempt} of #{limit}"
        @log.call("#{@phase} in #{Task::RETRY_SECONDS} seconds · byte #{@position} of #{@size}")
        wait_before_retry
        return if @stopping
        return failure('Retries disabled') if attempt > @retries.call
        return failure('Source missing or changed') if @same_disc && !@same_disc.call
      end
    end

    def wait_before_retry
      (Task::RETRY_SECONDS * 10).times do
        break if @stopping
        sleep 0.1
      end
    end

    def command(offset)
      args = [@ffmpeg, '-nostdin', '-v', 'warning', '-f', 'data', '-raw_packet_size', BLOCK.to_s]
      args.concat(['-skip_initial_bytes', offset.to_s]) if offset.positive?
      args + @input + %w[-map 0:d -c copy -f data pipe:1]
    end

    def read_source(pipe)
      # Include the last complete block even when EOF split the next one.
      overlap = @last + @partial
      Open3.popen3(*command(@position - overlap.bytesize)) do |stdin, raw, err, child|
        @child = child
        begin
          stdin.close
          raw.binmode
          errors = Thread.new { err.binmode.each_line(4096) { |line| @diagnostics.write(line, 'FFmpeg reader') } }
          return if @stopping
          return unless overlap.empty? || align(raw, overlap, pipe)
          @phase = nil
          while (chunk = raw.read(BLOCK - @partial.bytesize))
            forward(pipe, chunk)
          end
          child.value
        ensure
          terminate(child)
          errors&.join
          @child = nil
        end
      end
    end

    # libbluray can seek to an earlier access point. Search a bounded
    # window, carrying a possible match across reads. Never skip forward
    # past missing bytes or send the overlap to the MKV writer twice.
    def align(raw, overlap, pipe)
      window = ''.b
      skipped = 0
      while skipped <= MAX_PREROLL && (chunk = raw.read(BLOCK))
        window << chunk
        next if window.bytesize < overlap.bytesize
        if (index = window.index(overlap))
          break if skipped + index > MAX_PREROLL || (skipped + index) % 192 != 0
          @log.call("Verified #{overlap.bytesize} overlapping bytes · Resuming at byte #{@position}")
          rest = window.byteslice(index + overlap.bytesize..)
          forward(pipe, rest) unless rest.empty?
          return true
        end
        discard = window.bytesize - overlap.bytesize + 1
        skipped += discard
        window = window.byteslice(discard..)
      end
      return false if skipped.zero? && window.bytesize < overlap.bytesize
      failure('Source overlap mismatch')
      false
    end

    def forward(pipe, chunk)
      if @position.zero? && !@pids.empty? && (0...8).count { |i| chunk.getbyte(i * 192 + 4) == 0x47 } >= 5
        @window = PacketWindow.new(BLOCK, @pids, &method(:reread))
      end
      @window ? @window.push(pipe, chunk) : pipe.write(chunk)
      @position += chunk.bytesize
      bytes = @partial.empty? ? chunk : @partial + chunk
      if bytes.bytesize >= BLOCK
        @last = bytes.byteslice(0, BLOCK)
        @partial = bytes.byteslice(BLOCK..)
      else
        @partial = bytes
      end
    end

    def reread(start, guard, length, right)
      tries = 0
      original_phase = @phase
      begin
        10.times do
          break if @stopping || @retries.call.zero?
          if @same_disc && !@same_disc.call
            raise Problem, 'Source missing or changed during packet recovery'
          end
          speed(true) if tries.zero?
          tries += 1
          @phase = "Rereading damaged region #{tries}/10"
          @diagnostics.write("#{@phase} · byte #{start} · #{length} bytes")
          candidate = read_region(start, guard, length, right)
          return [true, tries] if candidate && yield(candidate)
        end
        [false, tries]
      ensure
        speed(false) if tries.positive?
        @phase = original_phase
      end
    end

    def speed(limited)
      return unless @speed
      @log.call("Blu-ray speed · #{limited ? '1× requested' : 'Restore maximum'} · #{@speed.call(limited)}")
    rescue StandardError => e
      @log.call("Blu-ray speed request failed · #{e.message}")
    end

    def read_region(start, guard, length, right)
      offset = start - guard.bytesize
      Open3.popen2(*command(offset), err: File::NULL) do |stdin, raw, child|
        @retry_child = child
        begin
          stdin.close
          return if @stopping
          raw.binmode
          buffer = ''.b
          needed = guard.bytesize + length + right.bytesize
          while (chunk = raw.read(BLOCK))
            buffer << chunk
            break if buffer.bytesize > MAX_PREROLL + needed + BLOCK
            next if buffer.bytesize < needed
            index = guard.empty? ? 0 : buffer.index(guard, [buffer.size - chunk.size - needed, 0].max)
            while index && index + needed <= buffer.size
              pos = index + guard.size
              if index <= MAX_PREROLL && (index % 192).zero? && buffer.byteslice(pos + length, right.size) == right
                return buffer.byteslice(pos, length)
              end
              return if guard.empty? || index > MAX_PREROLL
              index = buffer.index(guard, index + 1)
            end
          end
          nil
        ensure
          terminate(child)
          @retry_child = nil
        end
      end
    rescue SystemCallError, IOError => e
      @diagnostics.write("Region retry failed · #{e.message}")
      nil
    end

    def terminate(child)
      Process.kill('KILL', child.pid) if child&.alive?
    rescue Errno::ESRCH
      # Already exited.
    end
  end
end
