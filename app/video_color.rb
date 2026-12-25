# frozen_string_literal: true

module RipStation
  # The encoder may accept a job while silently converting it to eight-bit
  # SDR. Check the actual MKV before allowing it to be published.
  class VideoColor
    COLORS = %w[color_primaries color_transfer color_space color_range].freeze
    DYNAMIC = /DOVI|Dolby Vision|HDR10\+|Dynamic Metadata|SMPTE.?2094/i

    def initialize(stream)
      @stream = stream
      @colors = stream.slice(*COLORS).reject { |_, v| %w[unknown unspecified reserved].include?(v) }
      @ten_bit = ten_bit?(stream)
      @hdr = %w[smpte2084 arib-std-b67].include?(stream['color_transfer'])
      @metadata = static_data(stream.fetch('side_data_list', []))
      @dynamic = dynamic?(stream)
    end

    def inspect_frames?
      @hdr || @ten_bit || @stream['codec_name'] == 'hevc'
    end

    def read_frames(report)
      data = side_data(report)
      @dynamic ||= data.any? { |s| s['side_data_type'].to_s.match?(DYNAMIC) }
      @metadata.merge!(static_data(data))
    end

    def encode_args(profile, rate)
      raise EncoderError, 'Dolby Vision or dynamic HDR cannot be safely re-encoded' if @dynamic
      unless %w[yuv420p yuvj420p yuv420p10le nv12 p010le].include?(@stream['pix_fmt'])
        raise EncoderError, 'Unsupported pixel format for 2D compression'
      end
      if @ten_bit || @hdr || !@metadata.empty?
        raise EncoderError, 'Choose H.265 to preserve 10-bit video' unless profile['bd3d_codec'] == 'h265'
        raise EncoderError, 'Incomplete HDR color information' if (@hdr || !@metadata.empty?) && (!@hdr || !@ten_bit || @colors['color_primaries'] != 'bt2020')
      end
      args = BD3D.video_args(profile, fps: rate, ten_bit: @ten_bit)
      args.concat(%w[-fps_mode passthrough])
      if %w[tt bb tb bt].include?(@stream['field_order'])
        args.concat(%w[-vf bwdif=mode=send_frame:deint=interlaced])
      end
      @colors.each do |name, value|
        raise EncoderError, 'Unsupported video color tag' unless value.match?(/\A[\w-]+\z/)
        flag = { 'color_transfer' => 'color_trc', 'color_space' => 'colorspace' }.fetch(name, name)
        args.concat(["-#{flag}:v:0", value])
      end
      if !@metadata.empty? && profile['bd3d_encoder'] == 'cpu'
        args.concat(['-x265-params', @metadata.map { |key, value| "#{key}=#{value}" }.join(':')])
      end
      args
    end

    def verify!(output)
      raise EncoderError, '10-bit video was lost' if @ten_bit && !ten_bit?(output)
      if (@hdr || @ten_bit) && !@colors.all? { |k, v| output[k] == v }
        raise EncoderError, 'HDR or 10-bit color tags changed'
      end
      return if @metadata.empty? && !@dynamic
      data = side_data(yield)
      if @dynamic && !dynamic?(output) && data.none? { |s| s['side_data_type'].to_s.match?(DYNAMIC) }
        raise EncoderError, 'Dynamic HDR metadata missing from MKV'
      end
      saved = static_data(output.fetch('side_data_list', []) + data)
      raise EncoderError, 'HDR mastering or content light metadata changed' unless @metadata == saved
    end

    private

    def ten_bit?(stream)
      stream['pix_fmt'].to_s.match?(/(?:p10|p010)/) || stream['bits_per_raw_sample'].to_i == 10
    end

    def dynamic?(stream)
      stream['codec_tag_string'].to_s.match?(/\Advhe|dvh1/i) ||
        stream.fetch('side_data_list', []).any? { |s| s['side_data_type'].to_s.match?(DYNAMIC) }
    end

    def side_data(report)
      frames = report.fetch('frames', [])
      raise EncoderError, 'Cannot inspect video color metadata' if frames.empty?
      frames.flat_map { |frame| frame.fetch('side_data_list', []) }
    end

    def static_data(entries)
      result = {}
      entries.each do |data|
        case data['side_data_type']
        when 'Mastering display metadata'
          pairs = { 'G' => 'green', 'B' => 'blue', 'R' => 'red', 'WP' => 'white_point' }
          gamut = pairs.map do |symbol, name|
            coords = %w[x y].map { |axis| (Rational(data.fetch("#{name}_#{axis}")) * 50_000).round }
            "#{symbol}(#{coords.join(',')})"
          end.join
          light = %w[max min].map { |key| (Rational(data.fetch("#{key}_luminance")) * 10_000).round }
          result['master-display'] = "#{gamut}L(#{light.join(',')})"
        when 'Content light level metadata'
          result['max-cll'] = [Integer(data.fetch('max_content')), Integer(data.fetch('max_average'))].join(',')
        end
      end
      result
    rescue KeyError, TypeError, ArgumentError, ZeroDivisionError
      raise EncoderError, 'Invalid HDR mastering metadata'
    end
  end
end
