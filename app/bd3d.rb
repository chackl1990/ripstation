# frozen_string_literal: true

module RipStation
  # The same profile drives the UI, the encoder checks and both kinds of rip.
  module BD3D
    QUALITY = %w[normal high very_high].freeze

    def self.encoder(name, unit, h264, h265)
      { name: name, unit: unit, field: "bd3d_#{unit.downcase}",
        levels: { 'h264' => QUALITY.zip(h264).to_h, 'h265' => QUALITY.zip(h265).to_h } }
    end

    ENCODERS = {
      'cpu' => encoder('CPU', 'CRF', [21, 18, 16], [23, 20, 18]),
      'qsv' => encoder('Intel QSV', 'ICQ', [23, 20, 17], [25, 22, 19]),
      'nvenc' => encoder('NVIDIA NVENC', 'CQ', [22, 19, 16], [24, 21, 18]),
      'amf' => encoder('AMD AMF', 'QVBR', [24, 21, 18], [26, 23, 20])
    }.freeze
    PRESETS = %w[speed balanced quality].freeze
    OPTIONS = { 'bd3d_encoder' => 'cpu', 'bd3d_preset' => 'balanced', 'bd3d_qsv_compat' => false,
                'bd3d_half_suffix' => '.3D.HSBS', 'bd3d_suffix' => '.3D.SBS',
                'bd3d_icq' => 20, 'bd3d_cq' => 19, 'bd3d_qvbr' => 21, 'bd3d_memory_gb' => 8 }.freeze

    module_function

    def validate!(cfg)
      raise Problem, 'Invalid video encoder' unless ENCODERS.key?(cfg['bd3d_encoder'])
      unless cfg['bd3d_memory_gb'].is_a?(Integer) && cfg['bd3d_memory_gb'].between?(0, 1024)
        raise Problem, 'Choose a GPU encode memory limit from 1 to 1024 GB, or 0 for unlimited'
      end
      raise Problem, 'Invalid encoding preset' unless PRESETS.include?(cfg['bd3d_preset'])
      raise Problem, 'Invalid video codec' unless %w[h264 h265].include?(cfg['bd3d_codec'])
      raise Problem, 'Invalid video quality' unless cfg['bd3d_quality'] == 'custom' || QUALITY.include?(cfg['bd3d_quality'])
      cfg.values_at('bd3d_half_suffix', 'bd3d_suffix').each do |tag|
        next if tag.empty? || (tag.match?(/\A[.a-zA-Z0-9_()\[\] -]{1,24}\z/) && tag.match?(/[a-zA-Z0-9]/) &&
                               !tag.include?('..') && !tag.match?(/[. ]\z|(?:\A|\.)mkv\z/i))
        raise Problem, 'Enter a short SBS suffix without a path or .mkv extension, or leave it empty'
      end
      ENCODERS.each_value do |spec|
        unless (1..51).cover?(cfg[spec[:field]])
          raise Problem, "Custom #{spec[:unit]} must be between 1 and 51"
        end
      end
    end

    def suffix(cfg)
      field = cfg['sbs'] == 'half' ? 'bd3d_half_suffix' : 'bd3d_suffix'
      tag = cfg.fetch(field, OPTIONS[field])
      tag.match?(/\A[a-z0-9]/i) ? ".#{tag}" : tag
    end

    def level(cfg)
      spec = ENCODERS.fetch(cfg.fetch('bd3d_encoder'))
      quality = cfg.fetch('bd3d_quality')
      return cfg.fetch(spec[:field]) if quality == 'custom'
      spec[:levels].fetch(cfg.fetch('bd3d_codec')).fetch(quality)
    end

    def profile(cfg)
      spec = ENCODERS.fetch(cfg.fetch('bd3d_encoder'))
      codec = cfg['bd3d_codec'] == 'h265' ? 'H.265' : 'H.264'
      layout = cfg['sbs'] ? "#{cfg['sbs'].capitalize} SBS" : '2D'
      label = "#{layout} · #{codec} · #{spec[:name]} · #{spec[:unit]} #{level(cfg)} · #{cfg['bd3d_preset'].capitalize}"
      qsv_compat?(cfg) ? "#{label} · IDR 2 s" : label
    end

    def qsv_compat?(cfg)
      cfg['bd3d_encoder'] == 'qsv' && cfg['bd3d_codec'] == 'h265' && cfg['bd3d_qsv_compat']
    end

    def device_args(cfg)
      # Bind oneVPL to Intel hardware even when Windows uses a different primary GPU.
      cfg['bd3d_encoder'] == 'qsv' ? %w[-init_hw_device qsv=qs:hw_any,child_device_type=d3d11va] : []
    end

    def video_args(cfg, fps: [24_000, 1001], ten_bit: false)
      encoder = cfg.fetch('bd3d_encoder')
      hevc = cfg.fetch('bd3d_codec') == 'h265'
      preset = PRESETS.index(cfg.fetch('bd3d_preset'))
      value = level(cfg).to_s
      tuning = %w[fast medium slow].fetch(preset)
      if encoder == 'cpu'
        return ['-pix_fmt', ten_bit ? 'yuv420p10le' : 'yuv420p', '-c:v', hevc ? 'libx265' : 'libx264', '-preset', tuning, '-crf', value]
      end
      args = ['-pix_fmt', ten_bit ? 'p010le' : 'nv12', '-c:v', "#{hevc ? 'hevc' : 'h264'}_#{encoder}"]
      case encoder
      when 'qsv'
        args += ['-preset', tuning, '-global_quality:v', value]
        if qsv_compat?(cfg)
          # Force a closed refresh at the very first frame and then at
          # roughly two-second intervals, including fractional frame rates.
          interval = (2 * fps.first.fdiv(fps.last)).round
          args += ['-flags:v', '+cgop', '-g:v', interval.to_s, '-forced_idr', '1',
                   '-force_key_frames:v', "expr:gte(n,n_forced*#{interval})"]
        end
        args
      when 'nvenc'
        args + ['-preset', %w[p2 p4 p6].fetch(preset), '-rc', 'vbr', '-cq', value, '-b:v', '0']
      when 'amf'
        # QVBR requires pre-analysis for both AVC and HEVC.
        args + ['-quality', PRESETS.fetch(preset), '-preanalysis', '1', '-rc', 'qvbr', '-qvbr_quality_level', value, '-b:v', '0']
      end
    end

    def probe_args(ffmpeg, cfg, size: [1920, 1080], fps: [24_000, 1001])
      width, height = size
      width *= 2 if cfg['sbs'] == 'full'
      pattern = "color=size=#{width}x#{height}:rate=#{fps.join('/')}"
      [ffmpeg, '-nostdin', '-hide_banner', '-v', 'error', '-xerror', '-abort_on', 'empty_output',
       *device_args(cfg), '-f', 'lavfi', '-i', pattern, '-frames:v', '8', *video_args(cfg, fps: fps), '-f', 'null', '-']
    end

    # Keep the first cause (driver, device, unsupported feature) instead of
    # FFmpeg's final cascade of empty-muxer messages and progress counters.
    def error_text(text)
      if text.match?(/cannot allocate memory|out of memory|error allocating the output packet/i)
        return 'FFmpeg could not allocate memory. Check the memory readings and limit in the job log.'
      end
      # libbluray can print untagged timestamp diagnostics before FFmpeg
      # reports the input packet that actually stopped the rip.
      stream = text[/\bcorrupt input packet in stream (\d+)\b/i, 1]
      return "Corrupt input packet in stream #{stream}" if stream

      text.each_line do |row|
        line = row.strip.sub(/\A\[[^\]]+ @ [a-fA-F0-9x]+\]\s*/, '')
        next if line.empty? || line.match?(/\A(?:\w+=|\[(?:info|warning|verbose)\])/)
        # FFmpeg leaves the second line of a PGS probe warning untagged.
        next if line.start_with?('Consider increasing the value for the ')
        return line.sub(/\A\[(?:error|fatal|panic)\]\s*/, '')[0, 300]
      end
      ''
    end
  end

  # Store the profiles independently, but share the encoder options, presets
  # and validation. A flat job has no stereo layout or SBS filename markers.
  module Video2D
    TYPES = %w[dvd_video bluray_video bluray_3d bluray_uhd].freeze
    MODES = %w[ffmpeg_copy ffmpeg_encode mkvmerge].freeze
    DIRECT_TYPES = %w[bluray_video bluray_3d bluray_uhd].freeze
    OPTIONS = BD3D::OPTIONS.except('bd3d_half_suffix', 'bd3d_suffix')
                          .transform_keys { |key| key.sub('bd3d_', 'video2d_') }.merge(
      'video2d_codec' => 'h264', 'video2d_quality' => 'high', 'video2d_crf' => 18,
      'video2d_test' => false, 'video2d_test_minutes' => 10
    ).freeze

    def self.encoder(cfg)
      BD3D::OPTIONS.merge(cfg.slice(*OPTIONS.keys).transform_keys { |key| key.sub('video2d_', 'bd3d_') })
    end

    def self.profile(cfg, disc)
      return '2D · MKVToolNix Direct' if cfg.dig('video_formats', disc[:kind]) == 'mkvmerge'
      cfg.dig('video_formats', disc[:kind]) == 'ffmpeg_copy' ? '2D · FFmpeg lossless' : BD3D.profile(encoder(cfg))
    end
  end
end
