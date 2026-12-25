# frozen_string_literal: true

module RipStation
  # RMS power in sliding 1/12-octave bands, sampled 120 times per decade.
  # The 131072-point transform resolves even the 1.16 Hz wide band at 20 Hz.
  class AudioSpectrum
    N = 131_072
    RATE = 44_100
    CENTERS = (0..360).map { |i| 20.0 * 10**(i / 120.0) }.freeze

    def initialize
      @cos = Array.new(N / 2) { |i| Math.cos(-2 * Math::PI * i / N) }
      @sin = Array.new(N / 2) { |i| Math.sin(-2 * Math::PI * i / N) }
      @window = Array.new(N) { |i| 0.5 - 0.5 * Math.cos(2 * Math::PI * i / N) }
      @energy = @window.sum { |w| w * w }
      @reverse = Array.new(N, 0)
      N.times { |i| @reverse[i] = (@reverse[i >> 1] >> 1) | ((i & 1) * (N / 2)) }
    end

    def bands(samples)
      frames = samples.size / 2
      raise Problem, 'Too few samples for the spectrum' if frames < N
      # Use overlapping Hann windows, including both ends of the recording.
      steps = (frames - N).fdiv(N / 2).ceil
      bins = Array.new(N / 2, 0.0)
      re = Array.new(N)
      im = Array.new(N)
      (0..steps).each do |step|
        start = 2 * (step * (frames - N) / [steps, 1].max)
        # Packing left and right as real and imaginary parts lets one FFT
        # measure both channels. Folding +/- bins cancels the cross terms.
        N.times do |i|
          j = @reverse[i]
          re[j] = samples[start + 2 * i] * @window[i]
          im[j] = samples[start + 2 * i + 1] * @window[i]
        end
        transform(re, im)
        1.upto(N / 2 - 1) do |k|
          bins[k] += re[k] * re[k] + im[k] * im[k] + re[-k] * re[-k] + im[-k] * im[-k]
        end
      end
      scale = 2.0 * N * @energy * (steps + 1)
      edge = 2.0**(1.0 / 24)
      CENTERS.map do |frequency|
        center = frequency * N / RATE
        low = center / edge
        high = center * edge
        power = 0.0
        (low.round..high.round).each do |k|
          width = [k + 0.5, high].min - [k - 0.5, low].max
          power += bins[k] * width
        end
        (10 * Math.log10(power / scale)).round(3) if power.positive?
      end
    end

    private

    # In-place radix-2 FFT. The input is already in bit-reversed order.
    def transform(re, im)
      half = 1
      cos = @cos
      sin = @sin
      while half < N
        stride = N / (2 * half)
        left = 0
        while left < N
          last = left + half
          phase = 0
          while left < last
            right = left + half
            x = re[right] * cos[phase] - im[right] * sin[phase]
            y = im[right] * cos[phase] + re[right] * sin[phase]
            re[right] = re[left] - x
            im[right] = im[left] - y
            re[left] += x
            im[left] += y
            left += 1
            phase += stride
          end
          left += half
        end
        half *= 2
      end
    end
  end
end
