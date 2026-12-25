# frozen_string_literal: true

module RipStation
  # One set of encoder options for the settings form, the CD rip and the test.
  # Only the values in this catalog can reach FFmpeg.
  class AudioEncoding
    def self.compression(max, default)
      { label: 'Compression level', values: (0..max).to_a, default: default }
    end

    def self.bitrate(default, rates = [64, 80, 96, 112, 128, 160, 192, 224, 256, 320])
      { label: 'Bitrate', values: rates, default: default, unit: ' kb/s' }
    end

    FORMATS = {
      'wav' => { name: 'WAV', ext: 'wav', lossless: true, fields: {} },
      'flac' => { name: 'FLAC', ext: 'flac', lossless: true, fields: {
        'flac_level' => compression(12, 5)
      } },
      'alac' => { name: 'ALAC', ext: 'm4a', lossless: true, fields: {
        'alac_level' => compression(2, 2)
      } },
      'wavpack' => { name: 'WavPack', ext: 'wv', lossless: true, fields: {
        'wavpack_level' => compression(3, 1)
      } },
      'aiff' => { name: 'AIFF', ext: 'aiff', lossless: true, fields: {} },
      'mp3' => { name: 'MP3', ext: 'mp3', lossless: false, fields: {
        'mp3_mode' => { label: 'Bitrate mode', values: %w[vbr cbr], labels: ['Variable (VBR)', 'Constant (CBR)'], default: 'vbr' },
        'mp3_quality' => { label: 'VBR quality', values: (0..9).to_a, default: 2, mode: 'vbr' },
        'mp3_bitrate' => bitrate(192).merge(mode: 'cbr')
      } },
      'aac' => { name: 'AAC', ext: 'm4a', lossless: false, fields: { 'aac_bitrate' => bitrate(192) } },
      'opus' => { name: 'Opus', ext: 'opus', lossless: false, fields: {
        'opus_bitrate' => bitrate(128, [48, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320, 384, 512]),
        'opus_vbr' => { label: 'Bitrate mode', values: %w[on constrained off],
                        labels: ['Variable (VBR)', 'Constrained VBR', 'Constant (CBR)'], default: 'on' }
      } },
      'vorbis' => { name: 'Ogg Vorbis', ext: 'ogg', lossless: false, fields: {
        'vorbis_quality' => { label: 'VBR quality', values: (-1..10).to_a, default: 5 }
      } },
      'wma' => { name: 'WMA', ext: 'wma', lossless: false, fields: { 'wma_bitrate' => bitrate(192) } }
    }.freeze
    FIELDS = FORMATS.values.map { |spec| spec[:fields] }.reduce(:merge).freeze
    DEFAULTS = FIELDS.transform_values { |field| field[:default] }.freeze

    def self.validate!(format, options)
      raise Problem, 'Invalid audio format' unless FORMATS.key?(format)
      unless options.is_a?(Hash) && options.size == FIELDS.size &&
             FIELDS.all? { |key, field| field[:values].any? { |v| v.eql?(options[key]) } }
        raise Problem, 'Invalid audio encoder settings'
      end
    end

    attr_reader :id, :options

    def initialize(settings)
      @id = settings.fetch('format')
      values = settings.fetch('audio_options')
      self.class.validate!(@id, values)
      @spec = FORMATS.fetch(@id)
      @options = values.slice(*@spec[:fields].keys)
      @options.delete(values['mp3_mode'] == 'vbr' ? 'mp3_bitrate' : 'mp3_quality') if @id == 'mp3'
    end

    def current?(settings)
      settings['format'] == @id && @options.all? { |k, v| settings['audio_options'][k] == v }
    end

    def name = @spec[:name]
    def extension = @spec[:ext]
    def lossless? = @spec[:lossless]

    def description
      return 'PCM 16-bit · 44.1 kHz' if @options.empty?
      @options.map do |key, value|
        field = FIELDS.fetch(key)
        next field[:labels][field[:values].index(value)] if field[:labels]
        "#{field[:label]} #{value}#{field[:unit]}"
      end.join(' · ')
    end

    def args
      case @id
      when 'wav' then %w[-c:a pcm_s16le -fflags +bitexact]
      when 'aiff' then %w[-c:a pcm_s16be -write_id3v2 1 -id3v2_version 3]
      when 'flac', 'alac', 'wavpack'
        ['-c:a', @id, '-compression_level', @options.fetch("#{@id}_level").to_s]
      when 'mp3'
        quality = @options['mp3_mode'] == 'cbr' ? bitrate : ['-q:a', @options.fetch('mp3_quality').to_s]
        %w[-c:a libmp3lame -id3v2_version 3] + quality
      when 'aac' then %w[-c:a aac -profile:a aac_low] + bitrate
      when 'opus' then %w[-c:a libopus -ar 48000 -vbr] + [@options.fetch('opus_vbr')] + bitrate
      when 'vorbis' then %w[-c:a libvorbis -q:a] + [@options.fetch('vorbis_quality').to_s]
      when 'wma' then %w[-c:a wmav2] + bitrate
      end
    end

    def filters(samples = nil, test: false)
      chain = []
      chain << "atrim=end_sample=#{samples}" if samples
      # At 44.1 kHz WMAv2 drops its first 2048-frame block on decode.
      # Pad after trimming so that both ends of each track are preserved.
      chain << 'adelay=2048S:all=1' if @id == 'wma'
      # Low-rate Opus can move the waveform a few frames earlier. Surround
      # the test signal with one 44.1/48 kHz resampling period on each side
      # so alignment can retain the entire reference in either direction.
      chain << 'adelay=147S:all=1,apad=pad_len=147' if test && @id == 'opus'
      chain.empty? ? [] : ['-af', chain.join(',')]
    end

    private

    def bitrate
      ['-b:a', "#{@options.fetch("#{@id}_bitrate")}k"]
    end
  end
end
