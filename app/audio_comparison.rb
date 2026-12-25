# frozen_string_literal: true

require 'tmpdir'
require 'digest'
require_relative 'store'
require_relative 'audio_spectrum'

module RipStation
  # A local round trip through the same encoder as an album. The browser
  # supplies only validated settings, never media, executable paths or flags.
  class AudioComparison
    SOURCE = File.expand_path('audio-reference.wav', __dir__)
    SHA256 = 'e8c97e9f48387317fe1c9695a358763cc31eef7093a5e1e0d76f46fa4cb24ed2'
    WINDOW = 4410 * 2 # 100 ms of interleaved stereo
    MAX_DELAY = 4096

    def initialize(ffmpeg, home)
      @ffmpeg = ffmpeg
      @tmp = File.join(home, 'tmp')
      @lock = Mutex.new
    end

    def run(settings)
      raise Problem, 'Invalid audio test request' unless settings.keys.sort == %w[audio_options format]
      encoding = AudioEncoding.new(settings)
      raise Problem, 'FFmpeg is unavailable on the station' unless @ffmpeg
      raise Problem, 'An audio test is already running' unless @lock.try_lock
      begin
        FileUtils.mkdir_p(@tmp)
        Dir.mktmpdir('audio-test-', @tmp) { |dir| measure(encoding, dir) }
      ensure
        @lock.unlock
      end
    end

    private

    def convert(source, target, args, input: [])
      command = [@ffmpeg, '-nostdin', '-v', 'error', '-xerror', '-n', '-protocol_whitelist', 'file',
                 *input, '-i', source, '-map', '0:a:0', '-map_metadata', '-1', *args, target]
      pid = Process.spawn(*command, in: File::NULL, out: File::NULL, err: File::NULL)
      child = Process.detach(pid)
      unless child.join(60)
        Process.kill('KILL', pid) rescue nil
        child.join
        raise Problem, 'FFmpeg timed out during the audio test'
      end
      raise Problem, 'FFmpeg could not process the test signal' unless child.value.success? && File.size?(target)
    end

    def measure(encoding, dir)
      raise Problem, 'The audio test reference has changed' unless Digest::SHA256.file(SOURCE).hexdigest == SHA256
      # The reference is mono. Copy each sample to both channels at unity
      # gain so the encoder sees the same stereo PCM format as a CD rip.
      stereo = File.join(dir, 'reference.s16le')
      convert(SOURCE, stereo, %w[-af pan=stereo|c0=c0|c1=c0 -c:a pcm_s16le -f s16le])
      frames = File.size(stereo) / 4
      encoded = File.join(dir, "encoded.#{encoding.extension}")
      decoded = File.join(dir, 'decoded.f64le')
      convert(stereo, encoded, encoding.filters(test: true) + encoding.args, input: %w[-f s16le -ar 44100 -ch_layout stereo])
      # Keep the decoded signal in Float64 through level matching and
      # subtraction. Opus also needs resampling from 48 kHz.
      convert(encoded, decoded, %w[-ar 44100 -ac 2 -c:a pcm_f64le -f f64le])
      decoded_frames, remainder = File.size(decoded).divmod(2 * 8)
      unless remainder.zero? && (decoded_frames - frames).abs <= 2 * MAX_DELAY
        raise Problem, 'Unexpected length of the decoded test signal'
      end
      input = File.binread(stereo).unpack('s<*').map! { |x| x / 32768.0 }
      output = File.binread(decoded).unpack('E*')
      delay = input == output ? 0 : alignment(input, output)
      padding = decoded_frames - frames - delay
      raise Problem, 'The decoder dropped part of the test signal' if delay.negative? || padding.negative?
      output.shift(delay * 2)
      output.pop(padding * 2)
      difference, levels = compare(input, output)
      fft = AudioSpectrum.new unless @original && levels[:silent]
      @original ||= fft.bands(input)
      residual = levels[:silent] ? Array.new(@original.size) : fft.bands(difference)
      levels.merge(name: encoding.name, settings: encoding.description, lossless: encoding.lossless?,
                   bytes: File.size(encoded), source_bytes: File.size(SOURCE), input_bytes: File.size(stereo),
                   frames: frames, duration: frames.fdiv(AudioSpectrum::RATE), delay: delay, padding: padding,
                   frequencies: AudioSpectrum::CENTERS.map { |f| f.round(3) },
                   original: @original, difference: residual)
    end

    # Cross-correlate a sparse section of the reference, then confirm the
    # offset on independent stereo samples near the end.
    def alignment(input, output)
      delay = (-MAX_DELAY..MAX_DELAY).max_by do |lag|
        dot = energy = 0.0
        i = 88_200
        256.times do
          y = output[i + 2 * lag]
          dot += input[i] * y
          energy += y * y
          i += 74
        end
        energy.positive? ? dot / Math.sqrt(energy) : -Float::INFINITY
      end
      dot = left = right = 0.0
      start = input.size - 88_200
      8192.times do |i|
        x = input[start + i]
        y = output[start + i + 2 * delay]
        dot += x * y
        left += x * x
        right += y * y
      end
      raise Problem, 'Could not align the decoded audio' unless dot > 0.3 * Math.sqrt(left * right)
      delay
    end

    # Compare unmodified samples for bit-exactness. One RMS gain over the
    # entire aligned stereo signal preserves channel and local level errors.
    def compare(input, output)
      exact = input == output
      reference = input.sum { |x| x * x } / input.size
      decoded = exact ? reference : output.sum { |x| x * x } / output.size
      raise Problem, 'Cannot match the decoded audio level' unless decoded.positive? && decoded.finite?

      gain = Math.sqrt(reference / decoded)
      difference = Array.new(input.size) { |i| input[i] - gain * output[i] }
      levels = statistics(reference, difference)
      [difference, levels.merge(exact: exact, decoded: db(decoded), gain_db: 20 * Math.log10(gain))]
    end

    # JSON null represents digital silence (-infinity dBFS), never a
    # fabricated noise floor. Average energy before converting to decibels.
    def statistics(reference, difference)
      peak = total = 0.0
      powers = difference.each_slice(WINDOW).filter_map do |block|
        energy = block.sum do |value|
          peak = value.abs if value.abs > peak
          value * value
        end
        # Include the last partial window in the overall RMS and peak,
        # but compare only full 100 ms windows for the minimum and maximum.
        total += energy
        energy / WINDOW if block.size == WINDOW
      end
      mean = total / difference.size
      { silent: peak.zero?, windows: powers.size, min: db(powers.min), max: db(powers.max), avg: db(mean), peak: db(peak * peak),
        reference: db(reference), separation: (db(reference / mean) if mean.positive?) }
    end

    def db(power)
      (10 * Math.log10(power)).round(3) if power.positive?
    end
  end
end
