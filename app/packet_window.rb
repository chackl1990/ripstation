# frozen_string_literal: true

module RipStation
  # Inspect M2TS before FFmpeg consumes it. Keep a previous block for a
  # packet spanning the boundary and a following block for alignment.
  class PacketWindow
    GUARD = 6144
    attr_reader :events

    def initialize(block, pids, &reread)
      @block, @pids, @reread = block, pids, reread
      @buffer = ''.b
      @previous = @guard = ''.b
      @state = [{}, {}, {}]
      @offset = 0
      @events = []
    end

    def push(pipe, bytes)
      @buffer << bytes
      while @buffer.size >= @block + GUARD
        process(pipe, @buffer.slice!(0, @block))
      end
    end

    def finish(pipe)
      process(pipe, @buffer.slice!(0, @buffer.size)) unless @buffer.empty?
      pipe.write(@previous)
    end

    private

    def process(pipe, current)
      before = @state.map(&:dup)
      faults = inspect_packets(current, @state, @offset)
      unless faults.empty?
        start = @offset - @previous.size
        original = @previous + current
        right = @buffer.byteslice(0, GUARD)
        # Recheck both blocks from the same initial counters. A seek may
        # land early, so require unchanged bytes on both sides of the edit.
        repaired, tries = @reread.call(start, @guard, original.size, right) do |candidate|
          next false if candidate == original
          # With neither external guard (a very short title), reject an
          # unrelated read even if it is itself a valid transport stream.
          if @guard.empty? && right.empty?
            next false unless candidate.start_with?(original.byteslice(0, 192)) &&
                              candidate.end_with?(original.byteslice(-192, 192))
          end
          state = (@prior_state || before).map(&:dup)
          first = candidate.byteslice(0, @previous.size)
          next false unless inspect_packets(first, state, start).empty?
          middle = state.map(&:dup)
          last = candidate.byteslice(@previous.size..)
          next false unless inspect_packets(last, state, @offset).empty?
          @previous, current, @state, before = first, last, state, middle
          true
        end
        faults.each { |fault| @events << [*fault, tries, repaired] }
      end
      pipe.write(@previous) unless @previous.empty?
      @guard = @previous.byteslice(-GUARD, GUARD) || ''.b
      @prior_state, @previous = before, current
      @offset += current.bytesize
    end

    # TS headers follow a four-byte arrival timestamp. A zero PES length
    # (common for video) is unbounded. Only count actual payload bytes.
    def inspect_packets(data, state, offset)
      counters, remaining, pts = state
      errors = []
      0.step(data.bytesize - 192, 192) do |i|
        if data.getbyte(i + 4) != 0x47
          errors << [offset + i, nil, 'sync byte', nil]
          next
        end
        flags = data.getbyte(i + 5)
        pid = ((flags & 31) << 8) | data.getbyte(i + 6)
        next unless @pids.include?(pid)
        header = data.getbyte(i + 7)
        payload = i + 8
        if header.anybits?(32)
          length = data.getbyte(payload)
          if length.positive? && data.getbyte(payload + 1).anybits?(128)
            counters.delete(pid)
            remaining.delete(pid)
          end
          payload += length + 1
        end
        errors << [offset + i, pid, 'transport error', pts[pid]] if flags.anybits?(128)
        next unless header.anybits?(16)
        last = counters[pid]
        cc = counters[pid] = header & 15
        if last && cc != ((last + 1) & 15)
          errors << [offset + i, pid, 'continuity', pts[pid]]
          remaining.delete(pid)
        end
        available = i + 192 - payload
        if available <= 0
          errors << [offset + i, pid, 'adaptation length', pts[pid]]
          next
        end
        if flags.anybits?(64)
          errors << [offset + i, pid, 'PES length', pts[pid]] if remaining.delete(pid)&.positive?
          if available >= 6 && data.byteslice(payload, 3) == "\x00\x00\x01".b
            size = data.getbyte(payload + 4) * 256 + data.getbyte(payload + 5)
            remaining[pid] = size + 6 if size.positive?
            if available >= 14 && data.getbyte(payload + 7).anybits?(128)
              a, b, c = data.byteslice(payload + 9, 5).unpack('Cnn')
              pts[pid] = ((a & 14) << 29) | ((b >> 1) << 15) | (c >> 1)
            end
          end
        end
        next unless remaining[pid]
        remaining[pid] -= available
        if remaining[pid].negative?
          errors << [offset + i, pid, 'PES overflow', pts[pid]]
          remaining.delete(pid)
        end
      end
      errors
    end
  end
end
