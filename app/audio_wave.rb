# frozen_string_literal: true

require_relative 'store'

module RipStation
  # CD-DA uses 588 stereo frames per sector. Only the data chunk participates
  # in a vote. Ancillary RIFF chunks can vary between otherwise identical rips.
  class AudioWave
    SECTOR = 2352
    BLOCK = SECTOR * 64
    attr_reader :path, :offset, :bytes

    def initialize(path)
      @path = path
      File.open(path, 'rb') do |io|
        riff, length, kind = io.read(12).to_s.unpack('a4Va4')
        unless riff == 'RIFF' && kind == 'WAVE' && length + 8 == io.size
          raise Problem, 'Incomplete or invalid WAV header'
        end
        format = nil
        until io.eof?
          id, size = io.read(8).to_s.unpack('a4V')
          raise Problem, 'Truncated WAV chunk' unless size && io.pos + size + (size & 1) <= io.size
          following = io.pos + size + (size & 1)
          case id
          when 'fmt '
            raise Problem, 'Invalid WAV format' if format || size < 16
            format = io.read(16).unpack('vvVVvv')
          when 'data'
            raise Problem, 'Multiple WAV data chunks' if @offset
            @offset, @bytes = io.pos, size
          end
          io.seek(following)
        end
        raise Problem, 'Expected 44.1 kHz stereo 16-bit PCM' unless format == [1, 2, 44_100, 176_400, 4, 16]
        raise Problem, 'Incomplete CD audio sectors' unless @bytes&.positive? && (@bytes % SECTOR).zero?
      end
    end

    def self.header(bytes)
      ['RIFF', bytes + 36, 'WAVEfmt ', 16, 1, 2, 44_100, 176_400, 4, 16, 'data', bytes].pack('a4Va8VvvVVvva4V')
    end

    # CTDB counts a left or right 16-bit value as one sample. Collapse
    # every changed word to its lowest bit for an equivalent local count.
    def self.sample_count(mask, length)
      return 0 if mask.zero?
      [1, 2, 4, 8].each { |shift| mask |= mask >> shift }
      low_bits = ((1 << (length * 8)) - 1) / 0xffff
      (mask & low_bits).to_s(2).count('1')
    end

    # Each bit position has an independent three-bit counter. The threshold
    # is 2 of 3, 3 of 5 or 4 of 7. A byte or sample need never repeat intact.
    def self.vote(blocks)
      return [blocks.first, 0, 0, 0, 0] if blocks.all? { |b| b == blocks.first }
      first = nil
      ones = twos = fours = differences = 0
      blocks.each do |block|
        value = block.unpack1('H*').to_i(16)
        first ||= value
        differences |= value ^ first
        carry = ones & value
        fours |= twos & carry
        twos ^= carry
        ones ^= value
      end
      majority = case blocks.size
                 when 3 then twos
                 when 5 then fours | (twos & ones)
                 when 7 then fours
                 end
      size = blocks.first.bytesize
      hex = majority.to_s(16).rjust(size * 2, '0')
      changed = first ^ majority
      [[hex].pack('H*'), differences.to_s(2).count('1'), changed.to_s(2).count('1'),
       sample_count(differences, size), sample_count(changed, size)]
    end

    def self.each_block(waves, tracks)
      inputs = []
      bytes = waves.first.bytes
      raise Problem, 'Incompatible audio passes' unless waves.all? { |wave| wave.bytes == bytes }
      waves.each do |wave|
        inputs << File.open(wave.path, 'rb')
        inputs.last.seek(wave.offset)
      end
      position = 0
      tracks.each_with_index do |track, i|
        limit = tracks[i + 1] ? tracks[i + 1][:frame] * SECTOR : bytes
        raise Problem, 'Invalid audio boundaries' unless position < limit && limit <= bytes
        while position < limit
          length = [BLOCK, limit - position].min
          blocks = inputs.map { |io| io.read(length) }
          raise Problem, 'Incomplete audio pass' unless blocks.all? { |b| b&.bytesize == length }
          yield blocks, track[:number], position, bytes
          position += length
        end
      end
    ensure
      inputs.each(&:close)
    end

    def self.combine(waves, tracks, destination)
      raise Problem, 'Expected 3, 5 or 7 complete reads' unless [3, 5, 7].include?(waves.size)
      differences = Hash.new(0)
      changed = disputed_samples = changed_samples = 0
      File.open(destination, 'wbx') do |out|
        out.write(header(waves.first.bytes))
        each_block(waves, tracks) do |blocks, number, position, bytes|
          yield position, bytes
          pcm, disputed, replaced, samples, replacements = vote(blocks)
          differences[number] += disputed if disputed.positive?
          changed += replaced
          disputed_samples += samples
          changed_samples += replacements
          out.write(pcm)
        end
      end
      [new(destination), differences, { differing: differences.values.sum, changed: changed, tracks: differences.size,
                                        differing_samples: disputed_samples, changed_samples: changed_samples }]
    end

    def self.compare(a, b, tracks)
      differences = Hash.new(0)
      each_block([a, b], tracks) do |blocks, number, position, _|
        yield position
        next if blocks.first == blocks.last
        left, right = blocks.map { |block| block.unpack1('H*').to_i(16) }
        differences[number] += (left ^ right).to_s(2).count('1')
      end
      differences
    end
  end
end
