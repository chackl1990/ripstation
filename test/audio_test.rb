# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../app/web'
require_relative 'admin_client'

class AudioTest < Minitest::Test
  include RipStation

  def setup
    @dir = Dir.mktmpdir('Audio lab ')
    @cfg = DEFAULTS.merge('paths' => { 'audio' => @dir }, 'audio_metadata' => false)
    @disc = { kind: 'audio', letter: 'X', label: 'CD' }
    @drive = Object.new
    rates = @rates = []
    commands = @commands = []
    def @drive.refresh_audio_cache(*)
      yield
      'Cache read completed'
    end
    @drive.define_singleton_method(:audio_speed) do |letter, rate, method, **|
      rates << [letter, rate]
      commands << method
      nil
    end
    @updates, @checks, @passes, @cue_commands = [], [], [], []
  end

  def teardown
    @web&.shutdown
    @thread&.join
    @station&.stop
    FileUtils.remove_entry(@dir)
  end

  def test_settings_and_legacy_backup
    settings = Settings.new(@dir)
    assert_equal 5, settings.current['audio_passes']
    refute settings.current['audio_always']
    [1, 2, 4, 6, 9, '5'].each { |n| assert_raises(Problem) { settings.validate('audio_passes' => n) } }
    [[3], [0, 4], ['4'], [4.0], [], nil].each do |bad|
      assert_raises(Problem) { settings.validate('audio_speeds' => { 'X' => bad }) }
    end
    [{ 'x' => 'standard' }, { 'A' => 'force' }, { 'Y' => [] }, nil].each do |bad|
      assert_raises(Problem) { settings.validate('audio_speed_methods' => bad) }
    end
    settings.save('audio_passes' => 7, 'audio_always' => true,
                  'audio_speed_methods' => { 'X' => 'streaming', 'Y' => 'standard' },
                  'audio_speeds' => { 'X' => [0], 'Y' => [1, 2, 4, 8, 12, 16] })
    assert_equal settings.current, Settings.new(@dir).current
    old = JSON.parse(BackupFormat.encode('settings' => DEFAULTS.except(*AUDIO_SETTINGS)))
    assert_raises(Problem) { BackupFormat.validate(old, settings) }
    old['version'] = '3.3.0'
    assert_equal settings.current, BackupFormat.validate(old, settings)['settings']
    old['version'] = '3.4.0'
    old['settings'] = JSON.parse(JSON.generate(DEFAULTS.except('audio_speed_methods')))
    validated = BackupFormat.validate(old, settings)['settings']
    assert_equal settings.current['audio_speed_methods'], validated['audio_speed_methods']
    assert_equal 5, validated['audio_passes']
    assert_empty validated['audio_speeds']
    old['version'] = '3.4.1'
    assert_raises(Problem) { BackupFormat.validate(old, settings) }
  end

  def test_encoder_choices_are_validated_and_old_backups_preserve_them
    settings = Settings.new(@dir)
    options = AudioEncoding::DEFAULTS.merge('flac_level' => 12, 'mp3_mode' => 'cbr', 'mp3_bitrate' => 320)
    settings.save('format' => 'alac', 'audio_options' => options)
    assert_equal options, Settings.new(@dir).current['audio_options']
    doc = JSON.parse(BackupFormat.encode('settings' => settings.current))
    assert_equal settings.current, BackupFormat.validate(doc, settings)['settings']
    doc['settings'].delete('audio_options')
    assert_raises(Problem) { BackupFormat.validate(doc, settings) }
    doc['version'] = '3.4.2'
    doc['settings']['format'] = 'mp3'
    assert_equal options, BackupFormat.validate(doc, settings)['settings']['audio_options']
    [
      { 'mp3_mode' => 'auto' }, { 'mp3_bitrate' => 202 }, { 'mp3_bitrate' => '128' },
      { 'flac_level' => 1.0 }, { 'flac_level' => 13 }, { 'opus_vbr' => '-i' },
      { 'wavpack_level' => -1 }, { 'extra' => 'argument' }
    ].each do |bad|
      assert_raises(Problem) { settings.validate('audio_options' => options.merge(bad)) }
    end
    assert_raises(Problem) { settings.validate('format' => '../file') }
    assert_equal 5, AudioEncoding::FORMATS.count { |_, spec| spec[:lossless] }
    assert_equal 5, AudioEncoding::FORMATS.count { |_, spec| !spec[:lossless] }
    assert_equal %w[-c:a flac -compression_level 12], AudioEncoding.new('format' => 'flac', 'audio_options' => options).args
    assert_equal %w[-c:a libmp3lame -id3v2_version 3 -b:a 320k], AudioEncoding.new('format' => 'mp3', 'audio_options' => options).args
    assert_equal %w[-c:a libmp3lame -id3v2_version 3 -q:a 2], AudioEncoding.new(DEFAULTS.merge('format' => 'mp3')).args
  end

  def test_change_only_active_parameters_during_encoding
    @cfg['format'] = 'flac'
    current = @cfg
    progress = lambda do |update|
      next unless update[:percent].to_f > 90
      current = @cfg.merge('audio_options' => AudioEncoding::DEFAULTS.merge('flac_level' => 12))
    end
    result = runner([1], verified: true, automation: -> { current }, progress: progress).run
    assert_equal 1, @passes.size
    assert_equal 2, @updates.count { |u| u[:phase] == 'Encoding tracks · FLAC' }
    assert_equal 2, Dir.glob(File.join(result[:path], '*.flac')).size
    assert_match(/Encoder settings +Compression level 12/, File.read(File.join(result[:path], AudioReport::FILE)))
    changes = current['audio_options'].merge('aac_bitrate' => 96)
    assert AudioEncoding.new(current).current?(current.merge('audio_options' => changes))
    fixed = DEFAULTS.merge('format' => 'mp3')
    assert AudioEncoding.new(fixed).current?(fixed.merge('audio_options' => changes.merge('mp3_bitrate' => 320)))
  end

  def test_measurement_levels_alignment_and_stereo_spectrum
    analyzer = AudioComparison.new(nil, @dir)
    n = AudioComparison::WINDOW
    diff = Array.new(n, -0.5) + Array.new(n, 0.25)
    levels = analyzer.send(:statistics, 1.0, diff)
    assert_in_delta(-12.041, levels[:min], 0.001)
    assert_in_delta(-6.021, levels[:max], 0.001)
    assert_in_delta(-8.062, levels[:avg], 0.001)
    assert_equal levels[:max], levels[:peak]
    assert_equal(-levels[:avg], levels[:separation])
    # A partial window still contributes to the overall RMS and peak.
    final_frame = [1.0, -1.0]
    tail = analyzer.send(:statistics, 1.0, Array.new(n, 0.0) + final_frame)
    assert_equal 1, tail[:windows]
    assert_nil tail[:min]
    assert_nil tail[:max]
    assert_in_delta 10 * Math.log10(2.0 / (n + 2)), tail[:avg], 0.001
    assert_equal 0.0, tail[:peak]
    refute tail[:silent]
    random = Random.new(123)
    original = Array.new(200_000) { random.rand - 0.5 }
    assert_equal 529, analyzer.send(:alignment, original, Array.new(1058, 0.0) + original)
    assert_raises(Problem) { analyzer.send(:alignment, original, Array.new(original.size, 0.0)) }
    # Opposite polarity cancels in a mono downmix. Each channel separately
    # contains a full-scale 1 kHz sine, i.e. -3.01 dBFS RMS in this band.
    signal = Array.new(AudioSpectrum::N * 2) do |i|
      (i.even? ? 1 : -1) * Math.sin(2 * Math::PI * 1000 * (i / 2) / 44_100)
    end
    powers = AudioSpectrum.new.bands(signal)
    centers = AudioSpectrum::CENTERS
    assert_equal [20, 200, 2000, 20_000], centers.values_at(0, 120, 240, 360)
    peak = centers.each_index.min_by { |i| (centers[i] - 1000).abs }
    assert_in_delta(-3.01, powers[peak], 0.01)
    assert_operator powers[peak + 3], :<, -85
    assert_operator powers[peak - 3], :<, -85
  end

  def test_rms_matching_keeps_bit_exactness_separate_from_silence
    analyzer = AudioComparison.new(nil, @dir)
    original = [0.5, -0.5] * (AudioComparison::WINDOW / 2)
    half = original.map { |sample| sample / 2 }
    difference, levels = analyzer.send(:compare, original, half)
    refute levels[:exact]
    assert levels[:silent]
    assert difference.all?(&:zero?)
    assert_in_delta 6.0206, levels[:gain_db], 0.0001
    assert_in_delta(-12.041, levels[:decoded], 0.001)
    assert_nil levels[:avg]
    assert_raises(Problem) { analyzer.send(:compare, original, Array.new(original.size, 0.0)) }
    assert_raises(Problem) { analyzer.send(:compare, original, Array.new(original.size, Float::NAN)) }
  end

  def test_one_gain_across_channels_and_windows_preserves_float64_errors
    analyzer = AudioComparison.new(nil, @dir)
    n = AudioComparison::WINDOW
    original = Array.new(2 * n, 0.5)
    decoded = [0.5, 0.25] * (n / 2) + Array.new(n, 0.125)
    difference, levels = analyzer.send(:compare, original, decoded)
    gain = Math.sqrt(4.0 / (1 + 0.5**2 + 2 * 0.25**2))
    assert_in_delta 20 * Math.log10(gain), levels[:gain_db], 1e-12
    [0, 1, n].each { |i| assert_in_delta 0.5 - decoded[i] * gain, difference[i], 1e-14 }
    refute levels[:silent]

    # Equal and opposite changes below Float32 precision must survive.
    tiny = 2.0**-40
    decoded = [0.5 + tiny, 0.5 - tiny] * n
    difference, levels = analyzer.send(:compare, original, decoded)
    assert_equal [-tiny, tiny], difference.first(2)
    assert_in_delta 20 * Math.log10(tiny), levels[:avg], 0.001
    refute levels[:exact]
  end

  def test_low_bitrate_opus_preserves_the_full_measurement_interval
    settings = { 'format' => 'opus', 'audio_options' => AudioEncoding::DEFAULTS.merge('opus_bitrate' => 48) }
    assert_empty AudioEncoding.new(settings).filters
    result = AudioComparison.new('ffmpeg', @dir).run(settings)
    assert_equal 220_500, result[:frames]
    assert_equal 50, result[:windows]
    assert_equal 294, result[:delay] + result[:padding]
    assert result[:avg].finite?
    assert_in_delta result[:reference] - result[:decoded], result[:gain_db], 0.001
  end

  def test_audio_test_uses_unsaved_values_over_http_and_cleans_up
    @station = Station.new(@dir, Demo.new, { ffmpeg: 'ffmpeg' }, autostart: false)
    @web = Web.new(@station, port: 0, home: @dir)
    @thread = Thread.new { @web.start }
    http = AdminClient.setup(@web)
    http.read_timeout = 240
    headers = { 'Content-Type' => 'application/json', 'X-RipStation' => '1' }
    post = ->(payload) { http.post('/api/audio-test', JSON.generate(payload), headers) }
    original = @station.settings.current
    opts = AudioEncoding::DEFAULTS.merge('mp3_mode' => 'cbr', 'mp3_bitrate' => 192)
    payload = { 'format' => 'mp3', 'audio_options' => opts }
    assert_equal '422', post.call(payload.merge('source' => 'anything.wav')).code
    assert_equal '422', post.call(payload.merge('audio_options' => opts.merge('mp3_bitrate' => '192k -i'))).code
    reply = post.call(payload)
    assert_equal '200', reply.code, reply.body[0, 120]
    lossy = JSON.parse(reply.body)
    refute lossy['exact']
    assert_includes lossy['settings'], '192 kb/s'
    assert_equal 220_500, lossy['frames']
    assert_equal 50, lossy['windows']
    assert_equal 5.0, lossy['duration']
    assert_equal 441_148, lossy['source_bytes']
    assert_equal lossy['frames'] * 4, lossy['input_bytes']
    assert_in_delta 120_000, lossy['bytes'], 3000
    assert_in_delta(-14.998, lossy['reference'], 0.001)
    refute lossy['silent']
    assert_in_delta lossy['reference'] - lossy['decoded'], lossy['gain_db'], 0.001
    assert_operator lossy['min'], :<, lossy['avg']
    assert_operator lossy['avg'], :<, lossy['max']
    assert_operator lossy['max'], :<, lossy['peak']
    assert_equal 361, lossy['frequencies'].size
    assert_equal [20, 20_000], lossy['frequencies'].values_at(0,-1)
    assert lossy['difference'].all? { |v| v.finite? }
    # Independently calculated from the same reference using NumPy rfft.
    assert_equal [-45.213, -32.201, -39.424, -55.651], lossy['original'].values_at(0, 120, 240, 360)
    lossless = JSON.parse(post.call(payload.merge('format' => 'flac')).body)
    assert lossless['exact']
    assert lossless['silent']
    assert_equal 0.0, lossless['gain_db']
    assert_equal lossless['reference'], lossless['decoded']
    assert_equal lossy['original'], lossless['original']
    assert lossless['difference'].all?(&:nil?)
    assert lossless.values_at('min','max','avg','peak','separation').all?(&:nil?)
    assert_equal original, @station.settings.current
    assert_empty @station.journal.jobs
    assert_empty Dir.glob(File.join(@dir, 'tmp', 'audio-test-*'))
  end

  def test_speed_rejection_tries_streaming_immediately_and_restores_it
    attempts = []
    @drive.define_singleton_method(:audio_speed) do |letter, rate, method, restore:|
      attempts << [letter, rate, method, restore]
      1 if method == 'standard'
    end
    control = AudioSpeed.new(@drive, 'Y', 'auto')
    control.request(4)
    assert_equal 'SET STREAMING', control.command
    assert_includes control.response, 'SET CD SPEED failed (Windows 1)'
    assert_includes control.response, 'SET STREAMING accepted'
    control.request(8)
    assert_nil control.restore
    assert_equal [['Y', 4, 'standard', false], ['Y', 4, 'streaming', false],
                  ['Y', 8, 'streaming', false], ['Y', 0, 'streaming', true]], attempts
  end

  def test_speed_overshoot_only_changes_the_next_limited_read_on_this_drive
    x = AudioSpeed.new(@drive, 'X', 'auto')
    y = AudioSpeed.new(@drive, 'Y', 'auto')
    x.request(0)
    assert_nil x.assess(18.9)
    x.request(4)
    assert_nil x.assess(4.80)
    assert_includes x.assess(4.81), 'above'
    assert_equal %w[standard standard], @commands
    y.request(4)
    assert_nil y.assess(1.5)
    x.request(8)
    y.request(8)
    assert_equal %w[standard standard standard streaming standard], @commands
    assert_nil x.restore
    assert_nil y.restore
    assert_equal %w[streaming standard], @commands.last(2)
  end

  def test_both_commands_can_fail_without_losing_the_rip
    @drive.define_singleton_method(:audio_speed) { |_, _, method, **| method == 'streaming' ? 87 : 1 }
    @cfg['audio_passes'] = 3
    result = runner([1] * 3).run
    assert_equal 'completed', result[:state]
    report = File.read(File.join(result[:path], AudioReport::FILE), encoding: 'bom|utf-8')
    assert_includes report, 'SET STREAMING failed (Windows 87)'
    assert_includes report, 'No speed command succeeded'
  end

  def test_automatic_control_uses_the_completed_pass_average_and_keeps_all_three_reads
    @cfg.merge!('audio_passes' => 3, 'audio_speeds' => { 'X' => [2] })
    result = runner([1] * 3).run
    assert_equal 3, @passes.size
    assert_equal [0, 2, 2, 0], @rates.map(&:last)
    assert_equal %w[standard standard streaming streaming], @commands
    report = File.read(File.join(result[:path], AudioReport::FILE), encoding: 'bom|utf-8')
    assert_match(/Read 2.*SET CD SPEED accepted.*3.67×.*Speed check.*Read 3.*SET STREAMING accepted/m, report)
  end

  def test_speed_report_and_cleanup_when_streaming_is_selected
    @cfg.merge!('audio_passes' => 3, 'audio_speeds' => { 'X' => [2] }, 'audio_speed_methods' => { 'X' => 'streaming' })
    @disc[:model] = 'HL-DT-ST DVDRAM GH20NS10'
    result = runner([1] * 3).run
    assert_equal %w[streaming streaming streaming streaming], @commands
    assert_equal [0, 2, 2, 0], @rates.map(&:last)
    report = File.read(File.join(result[:path], AudioReport::FILE), encoding: 'bom|utf-8')
    assert_includes report, @disc[:model]
    assert_includes report, 'SET STREAMING accepted'
    assert_match(/Average speed +3.67×/, report)
    assert_match(/Requested speed +2×/, report)
    assert_equal 2, report.scan(/Average more than 20%/).length
    update = @updates.find { |u| u.dig(:speed_request, :target) == '2×' }
    assert_nil update[:read_speed]
    assert_equal 'SET STREAMING', update[:speed_request][:command]
  end

  def test_speed_is_restored_on_interrupted_pass_and_manual_command_is_respected
    @cfg.merge!('audio_speeds' => { 'X' => [1] }, 'audio_speed_methods' => { 'X' => 'standard' })
    task = runner([1, 1, 1])
    task.define_singleton_method(:audio_disc!) do
      @calls = @calls.to_i + 1
      raise Cancelled if @calls == 6
    end
    assert_raises(Cancelled) { task.run }
    assert_equal [0, 1, 1, 0], @rates.map(&:last)
    assert_equal ['standard'] * 4, @commands
  end

  def test_bit_thresholds_include_every_pattern_and_preserve_leading_zeros
    [3, 5, 7].each do |n|
      patterns = (0...(1 << n)).to_a
      blocks = n.times.map { |i| patterns.map { |pattern| pattern[i] * 0x81 }.pack('C*') }
      expected = patterns.map { |pattern| pattern.to_s(2).count('1') > n / 2 ? 0x81 : 0 }.pack('C*')
      output, differences, changed = AudioWave.vote(blocks)
      assert_equal expected, output
      assert_equal (patterns.length - 2) * 2, differences
      assert_equal expected.bytes.zip(blocks.first.bytes).count { |a, b| a != b } * 2, changed
    end
    assert_equal "\x07".b, AudioWave.vote(["\x03", "\x05", "\x06"]).first
    assert_equal 2, AudioWave.sample_count(0xf000_0000_ffff, 6)
    assert_equal 2, AudioWave.sample_count(0x0001_8000, 4)
    assert_equal 1, AudioWave.sample_count(0x0180, 4)
  end

  def test_wave_rejects_bad_headers_and_only_compares_pcm
    pcm = "\0".b * 2352
    a = File.join(@dir, 'one.wav')
    b = File.join(@dir, 'two.wav')
    header = AudioWave.header(pcm.bytesize)
    File.binwrite(a, header + pcm)
    other = header.dup
    other.insert(36, "JUNK\x01\x00\x00\x00a\x00".b)
    other[4, 4] = [other.bytesize - 8 + pcm.bytesize].pack('V')
    File.binwrite(b, other + pcm)
    tracks = [{ number: '01', frame: 0 }]
    assert_empty AudioWave.compare(AudioWave.new(a), AudioWave.new(b), tracks) {}
    File.binwrite(b, header + pcm[0...-1])
    assert_raises(Problem) { AudioWave.new(b) }
    header[24, 4] = [48_000].pack('V')
    File.binwrite(b, header + pcm)
    assert_raises(Problem) { AudioWave.new(b) }
  end

  def write_pass(dir, byte, offset: 6, verified: false, errors: 0)
    pcm = "\0".b * (150 * 2352)
    pcm.setbyte(0, byte)
    pcm.setbyte(75 * 2352, byte)
    File.binwrite(File.join(dir, 'audio.wav'), AudioWave.header(pcm.bytesize) + pcm)
    File.write(File.join(dir, 'audio.cue'), <<~CUE)
      REM ACCURATERIPID 00000001-00000001-00000001
      TITLE "Test album"
      PERFORMER "Grüße"
      FILE "audio.wav" WAVE
      TRACK 01 AUDIO
        INDEX 01 00:00:00
      TRACK 02 AUDIO
        INDEX 01 00:01:00
    CUE
    File.write(File.join(dir, 'audio.log'), <<~LOG)
      Read offset correction : #{offset}
        1  | 00:00:00 | 00:01:00 | 0 | 74
        2  | 00:01:00 | 00:01:00 | 75 | 149
      AccurateRip summary
      [AccurateRip ID: 00000001-00000001-00000001] found.
       01     [0ae85e77|13a13b00] (1+0/1) Accurately ripped
       02     [12345678|12345678] (0+1/2) #{verified ? 'Accurately ripped' : 'No match'}
    LOG
    File.open(File.join(dir, 'audio.log'), 'ab') { |io| io.write("End · #{File.basename(dir)}\r\n") }
    "Results     : 3,67x; #{errors} errors; 00:00:43"
  end

  def runner(values, verified: false, choice: nil, changed_offset: false, same_disc: nil, errors: 0, lookup: nil,
             automation: -> { @cfg }, progress: nil, album_title: nil, final_name: nil, &verify)
    task = Task.new({ cue: 'cue', ffmpeg: 'ffmpeg' }, @disc, @cfg, -> { false }, ->(_) {},
                    audio_drive: @drive, choose_audio: choice, same_disc: same_disc, album_lookup: lookup,
                    automation: automation, album_title: album_title, final_name: final_name) do |u|
      @updates << u
      progress&.call(u)
    end
    make = method(:write_pass)
    passes, checks, commands = @passes, @checks, @cue_commands
    task.define_singleton_method(:execute) do |argv, dir, **opts, &block|
      next super(argv, dir, **opts, &block) unless argv.first == 'cue'
      commands << argv
      passes << dir
      index = passes.length - 1
      make.call(dir, values.fetch(index), verified: verified, offset: changed_offset && index.positive? ? 4 : 6,
                errors: index.zero? ? errors : 0)
    end
    task.define_singleton_method(:verify_audio) do |wave, layout, allow_repair|
      checks << [File.basename(wave.path), layout, allow_repair]
      verify ? verify.call(wave) : { ar: 'Unavailable', ctdb: 'Not found' }
    end
    task
  end

  def test_cue_album_is_shown_during_the_first_read_before_a_wav_exists
    task = runner([1], verified: true)
    execute = task.method(:execute)
    updates = @updates
    seen = []
    task.define_singleton_method(:execute) do |argv, dir, **opts, &tick|
      if argv.first == 'cue'
        cue = File.join(dir, 'audio.cue')
        File.write(cue, "TITLE \"Incomplete\"\n")
        tick.call('')
        seen << updates.filter_map { |u| u[:display_title] }.last
        File.write(cue, "\uFEFFTITLE \"Test album\"\nTRACK 01 AUDIO\nTITLE \"Track title\"\nINDEX 01 00:00:00\n")
        tick.call('')
        seen << updates.filter_map { |u| u[:display_title] }.last
      end
      execute.call(argv, dir, **opts, &tick)
    end
    result = task.run
    assert_equal [nil, 'Test album'], seen
    assert_equal 'Test album', File.basename(result[:path])
  end

  def test_audio_timing_separates_read_speeds_retries_pcm_comparison_and_encoding
    @cfg.merge!('audio_always' => true, 'audio_passes' => 3, 'audio_speeds' => { 'X' => [4] })
    task = runner([1, 1, 1])
    execute = task.method(:execute)
    task.define_singleton_method(:execute) do |argv, dir, **opts, &tick|
      if argv.first == 'cue'
        File.binwrite(File.join(dir, 'audio.wav'), 'x' * (44 + 61 * 2352))
        tick.call('Progress : 40%; 4.00x')
        tick.call('Retry 1 : 5%; 2.00x') if dir.end_with?('Pass-3')
      elsif argv.include?('-progress')
        tick.call("out_time_us=500000\n")
      end
      execute.call(argv, dir, **opts, &tick)
    end
    assert_equal 'completed', task.run[:state]
    reads = @updates.filter_map { |u| u[:timing] if u[:speed_request] }
    assert_equal [0, 4, 4], reads.map { |step| step[:kind].last }
    assert_equal({ [:audio_read, 4] => 100 }, reads[1][:later])
    assert @updates.any? { |u| u[:position] == 100.0 * 61 / 150 }
    assert @updates.any? { |u| u[:phase]&.include?('Retry 1') && u.dig(:timing, :partial) }
    compare = @updates.find { |u| u[:phase] == 'Comparing audio and building WAV' }
    assert_equal 150 * AudioWave::SECTOR, compare.dig(:timing, :total)
    encoding = @updates.drop_while { |u| !u[:phase]&.start_with?('Encoding tracks') }
    assert_equal 150, encoding.first.dig(:timing, :total)
    [37.5, 112.5, 150].each { |pos| assert_includes encoding.map { |u| u[:position] }, pos }
  end

  def test_auto_stops_at_one_only_for_confirmed_whole_disc
    result = runner([1], verified: true).run
    assert_equal 1, @passes.length
    assert_equal [%w[cue -S -D X:]], @cue_commands
    report = File.read(File.join(result[:path], AudioReport::FILE), encoding: 'bom|utf-8')
    assert_match(/Read mode +Secure/, report)
    assert_includes report, 'CUETools extraction log · Read 1 of 1'
    assert_empty Dir.glob(File.join(result[:path], '*.log'))
    assert_equal [['X', 0]], @rates
    assert_includes result[:message], 'verified by AccurateRip'
    refute result[:audio_warning]
    assert_equal [['audio.wav', '0:75:150', false]], @checks
  end

  def test_album_retry_moves_the_same_complete_folder_after_five_seconds
    @cfg.merge!('audio_passes' => 7, 'audio_always' => true)
    task = runner([7] * 7, verified: true)
    attempts, waits = [], []
    task.define_singleton_method(:finish_output) do |tracks, target|
      attempts << [tracks, File.stat(tracks).ino]
      if attempts.size == 1
        Dir.mkdir(target) # Another drive finishes first.
        raise Errno::EACCES, 'Album temporarily locked'
      end
      super(tracks, target)
    end
    task.define_singleton_method(:wait_with_cancel) { |seconds| waits << seconds }
    result = task.run
    assert_equal 'completed', result[:state]
    assert_equal [5], waits
    assert_equal 2, attempts.size
    assert_equal attempts.first, attempts.last
    assert_equal 7, @passes.size
    assert_equal 1, @updates.count { |u| u[:phase]&.start_with?('Encoding tracks') }
    assert_equal File.join(@dir, 'Test album (2)'), result[:path]
    assert File.file?(File.join(result[:path], AudioReport::FILE))
    assert_empty Dir.glob("#{@dir}/*.partial")
  end

  def test_album_move_failure_preserves_tracks_and_report_even_with_cleanup
    [false, true].each do |keep|
      @passes.clear
      @cfg.merge!('keep_partial' => keep, 'retries' => 2)
      task = runner([1], verified: true)
      waits, moves = [], []
      task.define_singleton_method(:finish_output) do |tracks, _|
        moves << tracks
        raise Problem, 'Cannot move to album'
      end
      task.define_singleton_method(:wait_with_cancel) { |seconds| waits << seconds }
      result = task.run
      assert_equal 'failed', result[:state]
      assert result[:tracks_retained]
      assert_equal [5, 5], waits
      assert_equal [result[:path]] * 3, moves
      assert_equal 1, @passes.size
      assert_equal keep, Dir.exist?(@passes.first)
      assert_equal ['01 - Grüße - Track 01.wav', '02 - Grüße - Track 02.wav', AudioReport::FILE],
                   Dir.children(result[:path]).sort
      assert_operator result[:bytes], :>, 0
      assert_includes result[:message], 'Cannot move to album'
      refute Dir.exist?(File.join(@dir, 'Test album'))
    end
  end

  def test_album_retry_obeys_cancellation_and_live_retry_limit
    %i[cancel disable].each do |mode|
      @passes.clear
      @cfg['retries'] = 1
      task = runner([1], verified: true)
      moves = []
      task.define_singleton_method(:finish_output) do |tracks, _|
        moves << tracks
        raise Errno::EACCES
      end
      task.define_singleton_method(:wait_with_cancel) do |_|
        raise Cancelled, 'Cancelled by operator' if mode == :cancel
        @cfg['retries'] = 0
      end
      result = task.run
      assert_equal(mode == :cancel ? 'cancelled' : 'failed', result[:state])
      assert_equal [result[:path]], moves
      assert File.file?(File.join(result[:path], AudioReport::FILE))
    end
  end

  def test_failed_album_move_reaches_drive_and_history_without_another_rip
    @station = Station.new(@dir, Demo.new, {}, autostart: false)
    task = runner([1], verified: true)
    task.define_singleton_method(:finish_output) { |*| raise Errno::EACCES }
    task.define_singleton_method(:wait_with_cancel) { |_| }
    @station.define_singleton_method(:wait_for_drive) { |*| true }
    @station.define_singleton_method(:same_disc?) { |_| true }
    @station.define_singleton_method(:attempt_copy) { |*| task.run }
    @station.configure(@station.settings.current.merge('drives' => ['Y']))
    Timeout.timeout(8) { sleep 0.02 until @station.journal.jobs.any? }
    row = @station.snapshot[:drives].first
    job = @station.journal.jobs.first
    assert_equal 'failed', job[:state]
    assert row[:tracks_retained]
    assert_equal row[:path], job[:path]
    assert File.file?(File.join(job[:path], AudioReport::FILE))
    assert_equal 1, @passes.size
    assert_raises(Problem) { @station.command('retry', 'Y') }
  end

  def test_ctdb_can_confirm_a_single_read_but_failed_sectors_force_all_passes
    check = ->(_) { { ar: 'Not found', ctdb: 'Verified' } }
    result = runner([1], &check).run
    assert_equal 1, @passes.size
    assert_includes result[:message], 'verified by CTDB'
    refute result[:audio_warning]
    @passes.clear
    result = runner([1] * 5, errors: 2, &check).run
    assert_equal 5, @passes.size
    assert result[:audio_warning]
    report = File.read(File.join(result[:path], AudioReport::FILE), encoding: 'bom|utf-8')
    assert_match(/Failed sectors +2/, report)
  end

  def test_ambiguous_ctdb_entries_never_select_a_repair_or_prompt
    @cfg['audio_passes'] = 3
    result = runner([1, 2, 2], choice: ->(_) { flunk }) do |wave|
      { ar: 'Verified', ctdb: wave.path.end_with?('Combined.wav') ? 'Ambiguous repair' : 'No match' }
    end.run
    assert_equal 3, @passes.size
    assert result[:audio_warning]
    file = Dir.glob(File.join(result[:path], '01*.wav')).fetch(0)
    assert_equal 2, File.binread(file, 1, AudioWave.new(file).offset).ord
    assert_includes File.read(File.join(result[:path], AudioReport::FILE)), 'Ambiguous repair'
  end

  def test_no_confirmation_reads_all_five_despite_identical_first_three
    result = runner([1, 1, 1, 2, 2]).run
    assert_equal 5, @passes.size
    assert_equal [%w[cue -S -D X:]] * 5, @cue_commands
    assert_equal [0, 4, 8, 2, 4, 0], @rates.map(&:last)
    assert_equal [['audio.wav', '0:75:150', false], ['Combined.wav', '0:75:150', true]], @checks
    assert result[:audio_warning]
    text = File.read(File.join(result[:path], AudioReport::FILE), encoding: 'bom|utf-8')
    assert_match(/Differing bit positions +4/, text)
    assert_match(/Track 02 +2 differing bit positions/, text)
    assert_includes text, 'without external confirmation'
    assert_empty Dir.glob("#{@dir}/*.partial")
  end

  def test_forced_reads_check_the_combined_wave_even_when_all_verified
    @cfg.merge!('audio_passes' => 7, 'audio_always' => true, 'audio_speeds' => { 'X' => [8] })
    result = runner([7] * 7, verified: true) { { ar: 'Verified', ctdb: 'Verified' } }.run
    assert_equal 7, @passes.size
    assert_equal [%w[cue -B -C 0 -D X:]] * 7, @cue_commands
    assert_equal [0, 8, 8, 8, 8, 8, 8, 0], @rates.map(&:last)
    assert_equal [['Combined.wav', '0:75:150', true]], @checks
    assert_includes result[:message], 'AccurateRip and CTDB'
    assert_empty Dir.glob(File.join(result[:path], '*.log'))
    report = File.binread(File.join(result[:path], AudioReport::FILE)).force_encoding('UTF-8')
    assert_match(/Read mode +Burst \(C2 off\)/, report)
    assert_equal 1, report.count("\uFEFF")
    refute_match(/\r\r|\r(?!\n)|(?<!\r)\n/, report)
    logs = @updates.filter_map { |update| update[:audio_report] }.last[:logs]
    assert_equal 7, logs.length
    assert_equal (1..7).map(&:to_s), report.scan(/End · Pass-(\d)/).flatten
    logs.each_with_index do |log, i|
      assert_includes report, "CUETools extraction log · Read #{i + 1} of 7\r\n#{'-' * 62}\r\n" + log.gsub(/\r?\n/, "\r\n")
    end
    refute result[:audio_warning]
  end

  def test_saved_format_during_reads_and_encoding_reuses_the_selected_wave
    settings = Settings.new(@dir)
    @cfg.merge!('audio_always' => true, 'audio_passes' => 3)
    change = lambda do |update|
      if update[:phase]&.start_with?('Reading pass 2')
        settings.save('format' => 'flac')
      elsif update[:percent].to_f > 90 && settings.current['format'] == 'flac'
        settings.save('format' => 'mp3')
      end
    end
    result = runner([1, 2, 2], automation: -> { settings.current }, progress: change).run
    assert_equal 'wav', @cfg['format']
    assert_equal [%w[cue -B -C 0 -D X:]] * 3, @cue_commands
    assert_equal [['Combined.wav', '0:75:150', true]], @checks
    assert_equal ['Encoding tracks · FLAC', 'Encoding tracks · MP3'], @updates.filter_map { |u| u[:phase] }.grep(/Encoding/)
    album = result[:path]
    assert_equal @dir, File.dirname(album)
    assert_equal ['01 - Grüße - Track 01.mp3', '02 - Grüße - Track 02.mp3', AudioReport::FILE], Dir.children(album).sort
    assert_equal result[:bytes], Dir.glob(File.join(album, '*.mp3')).sum { |file| File.size(file) }
    assert_match(/Output +MP3/, File.read(File.join(album, AudioReport::FILE)))
    report = @updates.filter_map { |update| update[:audio_report] }.last
    rows = report[:sections].find { |s| s[:title] == 'Album' }[:rows]
    assert_equal 'MP3', rows.to_h['Output']
    assert_empty Dir.glob("#{@dir}/*.partial")
  end

  def test_selection_controls_actual_encoded_pcm_and_the_final_report
    @cfg.merge!('audio_passes' => 3, 'audio_always' => true)
    %w[ctdb majority].each do |selection|
      @passes.clear
      choose = lambda do |facts|
        assert_equal 6, facts[:differing]
        assert_equal 2, facts[:changed]
        assert_equal 2, facts[:differing_samples]
        assert_equal 2, facts[:changed_samples]
        assert_equal 1, facts[:samples]
        assert_equal 2, facts[:bits]
        assert_empty Dir.glob("#{@dir}/*.partial/tracks")
        selection
      end
      task = runner([3, 5, 6], choice: choose) do |wave|
        path = File.join(File.dirname(wave.path), 'Fixed.wav')
        data = File.binread(wave.path)
        assert_equal 7, data.getbyte(wave.offset)
        data.setbyte(wave.offset, 4)
        File.binwrite(path, data)
        { ar: 'Verified', before_ar: 'No match', ctdb: 'Verified', repaired: true, samples: 1, output: AudioWave.new(path) }
      end
      result = task.run
      file = Dir.glob(File.join(result[:path], '01*.wav')).fetch(0)
      assert_equal selection == 'ctdb' ? 4 : 7, File.binread(file, 1, AudioWave.new(file).offset).ord
      report = File.read(File.join(result[:path], AudioReport::FILE), encoding: 'bom|utf-8')
      assert_match(/Selected by user +#{selection == 'ctdb' ? 'CTDB repair' : 'Bit majority'}/, report)
      assert_includes report, 'Bits changed vs majority'
      assert_match(/Samples changed vs read 1 +2/, report)
      assert_match(/Differing samples +2/, report)
      assert result[:audio_warning]
    end
  end

  def test_changed_offset_or_disc_never_participates
    assert_raises(Conflict) { runner([1, 2], changed_offset: true).run }
    assert_empty Dir.glob("#{@dir}/*")
    @passes.clear
    calls = 0
    assert_raises(Conflict) { runner([1], same_disc: -> { (calls += 1) < 3 }).run }
    assert_equal 1, @passes.size
    assert_empty Dir.glob("#{@dir}/*")
  end

  def test_musicbrainz_id_matches_reference_toc_and_cuetools
    offsets = [150, 6614, 32_287, 54_041, 61_236, 88_129, 92_729, 115_276, 153_877]
    assert_equal 'IeldkVfIh1wep_M8CMuDvA0nQ7Q-', MusicBrainz.disc_id(offsets.map { |n| n - 150 }, 189_343 - 150)
    assert_equal '9rX8ENxM5qZtjjgCE_Uu0r8n46E-', MusicBrainz.disc_id([0, 75], 150)
    toc = [0, 26, 1, 2].pack('C*')
    [2, 3, 4].each_with_index { |s, i| toc << [0, 0x10, i + 1, 0, 0, 0, s, 0].pack('C*') }
    assert_equal ['9rX8ENxM5qZtjjgCE_Uu0r8n46E-', 2], MusicBrainz.from_toc(toc)
    assert_nil MusicBrainz.from_toc(toc[0...-1])
    toc.setbyte(3, 3)
    toc.setbyte(21, 0x14)
    toc.setbyte(25, 2)
    toc.setbyte(26, 36)
    toc << [0, 0x14, 170, 0, 0, 4, 10, 0].pack('C*')
    assert_equal ['9rX8ENxM5qZtjjgCE_Uu0r8n46E-', 2], MusicBrainz.from_toc(toc)
  end

  def test_audio_pregap_does_not_shift_the_second_track_in_the_combined_wave
    result = write_pass(@dir, 1)
    cue = File.join(@dir, 'audio.cue')
    log = File.join(@dir, 'audio.log')
    File.write(cue, File.read(cue).sub('INDEX 01 00:00:00', 'INDEX 01 00:00:15'))
    File.write(log, File.read(log).sub(' | 0 | 74', ' | 15 | 74'))
    pass = AudioPass.new(@dir, result)
    assert_equal '15:75:150', pass.layout
    assert_equal [0, 75], pass.sheet.tracks.map { |t| t[:frame] }
  end

  def album_fixture
    id = '9rX8ENxM5qZtjjgCE_Uu0r8n46E-'
    songs = ['Über uns', 'Licht / Schatten'].each_with_index.map do |title, i|
      { 'position' => i + 1, 'title' => title, 'artist-credit' => [{ 'name' => "Artist #{i + 1}" }] }
    end
    release = { 'id' => 'aaaaaaa1-bbbb-cccc-dddd-eeeeeeeeeeee', 'title' => 'Blüte',
                'artist-credit' => [{ 'name' => 'Various Artists' }], 'date' => '2025',
                'genres' => [{ 'name' => 'Classical', 'count' => 3 }],
                'media' => [{ 'discs' => [], 'tracks' => [] },
                            { 'position' => 2, 'discs' => [{ 'id' => id }], 'tracks' => songs }] }
    { 'id' => id, 'releases' => [release] }
  end

  def tagged_task(response, image)
    @cfg['audio_metadata'] = true
    service = Object.new
    service.define_singleton_method(:disc) { |id| response if id == response['id'] }
    service.define_singleton_method(:cover) { |release| image if release == response['releases'].first['id'] }
    lookup = AlbumLookup.new(service)
    lookup.start(response['id'], 2).join
    runner([1], verified: true, lookup: lookup)
  end

  def test_track_filenames_use_disc_numbers_and_fit_the_share
    sheet = CueSheet.new(<<~CUE)
      TRACK 9 AUDIO
        PERFORMER ""
        TITLE "   "
        INDEX 01 00:00:00
      TRACK 10 AUDIO
        PERFORMER "Grüße"
        TITLE "A:B"
        INDEX 01 00:01:00
    CUE
    tags = AudioTags.new(sheet, nil)
    task = runner([])
    assert_equal '09 - Unknown Artist - Track 09.wav', task.track_filename(sheet.tracks[0][:number], tags.for_track(0), 'wav')
    assert_equal '10 - Grüße - A_B.mp3', task.track_filename(sheet.tracks[1][:number], tags.for_track(1), 'mp3')
    fields = { artist: '🎤' * 100, title: 'ä楽' * 80 }
    name = task.track_filename('01', fields, 'flac')
    assert name.valid_encoding?
    assert_operator name.bytesize, :<=, 255
    assert_match(/\A01 - 🎤+ - ä楽.*\.flac\z/, name)
  end

  def test_all_formats_store_per_track_tags_and_a_real_front_cover
    png, status = Open3.capture2('ffmpeg', '-v', 'error', '-f', 'lavfi', '-i', 'color=blue:size=128x128',
                                 '-threads', '1', '-frames:v', '1', '-f', 'image2pipe', '-c:v', 'png', '-')
    assert status.success?
    AudioEncoding::FORMATS.each do |id, spec|
      @passes.clear
      @cfg['format'] = id
      ext = spec[:ext]
      path = tagged_task(album_fixture, png.b).run[:path]
      assert File.size?(File.join(path, 'cover.jpg')), ext
      jpg = File.binread(File.join(path, 'cover.jpg'))
      assert jpg.start_with?("\xff\xd8".b)
      files = Dir.glob(File.join(path, "*.#{ext}")).sort
      assert_equal ["01 - Artist 1 - Über uns.#{ext}", "02 - Artist 2 - Licht _ Schatten.#{ext}"],
                   files.map { |file| File.basename(file) }
      files.each_with_index do |file, i|
        data, status = Open3.capture2('ffprobe', '-v', 'error', '-of', 'json', '-show_streams', '-show_format', file)
        assert status.success?
        result = JSON.parse(data)
        audio = result['streams'].find { |stream| stream['codec_type'] == 'audio' }
        tags = result.dig('format', 'tags').to_h.merge(audio['tags'].to_h).transform_keys(&:downcase)
        assert_equal ['Über uns', 'Licht / Schatten'][i], tags['title'], ext
        assert_equal "Artist #{i + 1}", tags['artist']
        assert_equal 'Various Artists', tags['album_artist']
        assert_equal 'Blüte', tags['album']
        assert_equal 'Classical', tags['genre']
        assert_equal '2025', tags['date']
        assert_equal '2/2', tags['disc']
        assert_equal "#{i + 1}/2", tags['track']
        assert result['streams'].any? { |s| s.dig('disposition', 'attached_pic') == 1 }, ext
        picture, status = Open3.capture2('ffmpeg', '-v', 'error', '-i', file, '-map', '0:v:0', '-c', 'copy', '-f', 'image2pipe', '-')
        assert status.success?, id
        assert_equal jpg, picture.b, id
        next unless spec[:lossless]
        pcm, status = Open3.capture2('ffmpeg', '-v', 'error', '-i', file, '-map', '0:a:0', '-f', 's16le', '-')
        assert status.success?
        assert_equal "\x01".b + "\0".b * (75 * 2352 - 1), pcm.b
      end
      report = File.read(File.join(path, AudioReport::FILE), encoding: 'bom|utf-8')
      assert_includes report, 'MusicBrainz · Exact disc ID'
      assert_includes report, 'Artist 2 · Licht / Schatten'
    end
  end

  def test_cover_failure_and_non_matching_disc_never_block_a_rip
    path = tagged_task(album_fixture, '<html>error</html>'.b).run[:path]
    refute File.exist?(File.join(path, 'cover.jpg'))
    assert File.file?(File.join(path, '01 - Artist 1 - Über uns.wav'))
    @passes.clear
    response = album_fixture
    response['releases'].first['media'].last['discs'] = []
    path = tagged_task(response, 'invalid').run[:path]
    assert_equal 'Test album', File.basename(path)
    assert File.file?(File.join(path, '01 - Grüße - Track 01.wav'))
  end

  def duplicate_lookup
    response = album_fixture
    response['releases'] << response['releases'].first.merge('title' => 'Second edition',
                                                              'id' => 'aaaaaaa2-bbbb-cccc-dddd-eeeeeeeeeeee')
    response['releases'].first['cover-art-archive'] = { 'front' => false }
    response['releases'].last['cover-art-archive'] = { 'front' => true }
    client = Object.new
    client.define_singleton_method(:disc) { |_| response }
    client.define_singleton_method(:cover) { |_| nil }
    client.define_singleton_method(:thumbnail) { |_| "\x89PNG\r\n\x1a\n".b }
    lookup = AlbumLookup.new(client)
    lookup.start(response['id'], 2).join
    lookup
  end

  def test_conflicting_releases_use_cue_without_waiting_and_allow_an_explicit_choice
    @cfg['audio_metadata'] = true
    [nil, 1, 'cue'].each do |pick|
      @passes.clear
      @cfg['paths']['audio'] = File.join(@dir, "choice-#{pick}")
      lookup = duplicate_lookup
      token = lookup.status.fetch(:id)
      assert_equal 2, lookup.options(token).length
      assert_raises(Problem) { lookup.choose(token, -1) }
      lookup.choose(token, pick) if pick
      result = Timeout.timeout(8) { runner([1], verified: true, lookup: lookup).run }
      assert_equal pick == 1 ? 'Second edition' : 'Test album', File.basename(result[:path])
      report = File.read(File.join(result[:path], AudioReport::FILE), encoding: 'bom|utf-8')
      assert_includes report, pick == 1 ? 'MusicBrainz · Selected by user' : 'CUETools only'
      assert_nil lookup.status
      assert_raises(Problem) { lookup.choose(token, 0) }
    end
  end

  def test_album_title_edits_during_encoding_reuse_wav_and_update_every_track_and_report
    @cfg['audio_metadata'] = true
    lookup = duplicate_lookup
    lookup.choose(lookup.status[:id], 0)
    title = 'Early title'
    read_title = ->(**) { title }
    encodes = 0
    progress = lambda do |update|
      encodes += 1 if update[:phase]&.start_with?('Encoding tracks')
      title = 'Blüte: Zweite Ausgabe' if update[:percent].to_f > 90
    end
    job = runner([1], verified: true, lookup: lookup, progress: progress, album_title: read_title)
    path = job.run[:path]
    assert_equal 2, encodes
    assert_equal 1, @passes.size
    assert_equal 'Blüte - Zweite Ausgabe', File.basename(path)
    tracks = Dir.glob(File.join(path, '*.wav')).sort
    assert_equal ['01 - Artist 1 - Über uns.wav', '02 - Artist 2 - Licht _ Schatten.wav'], tracks.map { |f| File.basename(f) }
    tracks.each do |file|
      info, status = Open3.capture2('ffprobe', '-v', 'error', '-of', 'json', '-show_format', file)
      assert status.success?
      assert_equal title, JSON.parse(info).dig('format', 'tags', 'album')
    end
    report = File.read(File.join(path, AudioReport::FILE), encoding: 'bom|utf-8')
    assert_includes report, title
    refute_includes report, 'Early title'
    assert_includes report, 'Edited in RipStation'
    album = @updates.filter_map { |u| u[:audio_report] }.last[:sections].find { |s| s[:title] == 'Album' }
    assert_equal title, album[:rows].to_h['Album']
  end

  def test_last_title_edit_wins_before_moving_the_album_and_rename_only_changes_the_folder
    title = nil
    sealed = []
    read_title = lambda do |seal: false, expected: nil|
      if seal
        sealed << expected
        title = 'Late title'
      end
      title
    end
    path = runner([1], verified: true, album_title: read_title, final_name: -> { 'My folder' }).run[:path]
    assert_equal [nil, 'Late title'], sealed
    assert_equal 1, @passes.size
    assert_equal 'My folder', File.basename(path)
    assert_includes File.read(File.join(path, AudioReport::FILE)), 'Late title'
  end

  def test_exact_album_can_be_reviewed_and_switched_while_cover_is_pending
    loading = Queue.new
    release = Queue.new
    response = album_fixture
    client = Object.new
    client.define_singleton_method(:disc) { |_| response }
    client.define_singleton_method(:cover) do |_|
      loading << true
      release.pop
      nil
    end
    lookup = AlbumLookup.new(client)
    thread = lookup.start(response['id'], 2)
    Timeout.timeout(4) { loading.pop }
    title, choice = lookup.snapshot
    assert_equal 'Blüte', title
    assert_equal [1, 0, 'Blüte'], choice.values_at(:count, :selected, :album)
    token = choice[:id]
    assert_equal ['Blüte'], lookup.options(token).map { |option| option[:album] }
    assert_raises(Problem) { lookup.choose(token, 1) }
    lookup.choose(token, 'cue')
    assert_nil lookup.snapshot.first
    assert_equal 'cue', lookup.status[:selected]
    second = lookup.choose(token, 0)
    assert_equal 'Blüte', lookup.snapshot.first
    lookup.finish
    assert_equal ['Blüte', nil], lookup.snapshot
    assert_raises(Problem) { lookup.choose(token, 'cue') }
  ensure
    release.close
    thread&.join
    second&.join
  end

  def test_lookup_and_artwork_cannot_delay_encoding_or_overwrite_a_closed_job
    @cfg['audio_metadata'] = true
    response = album_fixture
    waiting = Queue.new
    client = Object.new
    client.define_singleton_method(:disc) { |_| waiting.pop; response }
    lookup = AlbumLookup.new(client)
    thread = lookup.start(response['id'], 2)
    result = Timeout.timeout(8) { runner([1], verified: true, lookup: lookup).run }
    assert_equal 'Test album', File.basename(result[:path])
    assert_includes File.read(File.join(result[:path], AudioReport::FILE)), 'Lookup not finished'
    assert thread.alive?
  ensure
    waiting << true
    thread&.join
    assert_nil lookup.status
  end

  def test_operator_prompt_on_lan_and_report_after_history_restore
    @station = Station.new(@dir, Demo.new, {}, autostart: false)
    albums = duplicate_lookup
    @station.define_singleton_method(:process) do |disc, _cfg|
      letter = disc[:letter]
      next unless letter == 'Y'
      report = { summary: 'Test', sections: [], logs: ['CUETools sample'] }
      @lock.synchronize do
        row = @states.fetch(letter)
        row.merge!(audio_report: report, report_id: row[:job_id], album_lookup: albums, display_title: 'Local album')
      end
      choice = await_audio_choice(letter, { bits: 3 }, -> { @closing })
      albums.finish
      @lock.synchronize do
        row = @states.fetch(letter)
        row.merge!(state: 'completed', message: choice)
        @journal.finish(row.slice(:kind, :label, :state, :message, :audio_report).merge(
          time: Time.now.iso8601, duration: 1, drive: letter))
      end
    end
    @station.configure(@station.settings.current.merge('drives' => ['Y']))
    @web = Web.new(@station, port: 0, home: @dir)
    @thread = Thread.new { @web.start }
    http = AdminClient.setup(@web)
    Timeout.timeout(4) { sleep 0.02 until @station.snapshot[:drives].first[:audio_choice] }
    row = JSON.parse(http.get('/api/status').body)['drives'].first
    refute row.key?('audio_report')
    assert_includes http.get("/api/audio-reports/#{row['report_id']}").body, 'CUETools sample'
    assert_raises(Problem) { @station.exclusive { flunk } }
    headers = { 'X-RipStation' => '1', 'Content-Type' => 'application/json', 'X-Forwarded-For' => '192.168.10.22' }
    album_id = row['album_choice']['id']
    assert_equal 'Local album', row['display_title']
    refute row.key?('album_lookup')
    releases = JSON.parse(http.get("/api/album-choices/#{album_id}").body)
    assert_equal 2, releases.size
    url = "/api/artwork/album/#{album_id}/#{releases.last['release']}"
    assert_equal '401', Net::HTTP.new('127.0.0.1', @web.port, nil).get(url).code
    cover = http.get(url)
    assert_equal '200', cover.code
    assert_equal 'image/png', cover.content_type
    assert_equal '404', http.get("/api/artwork/album/#{album_id}/#{releases.first['release']}").code
    assert_nil albums.status[:selected]
    select = JSON.generate(id: album_id, choice: 1)
    assert_equal '200', http.post('/api/album-choice', select, headers).code
    assert_equal 'Second edition', @station.snapshot[:drives].first.dig(:album_choice, :album)
    assert_equal 'Second edition', @station.snapshot[:drives].first[:display_title]
    assert_equal '200', http.post('/api/album-choice', JSON.generate(id: album_id, choice: 'cue'), headers).code
    assert_equal 'Local album', @station.snapshot[:drives].first[:display_title]
    @station.rename(row['job_id'], 'Manual title', preview: false)
    assert_equal '200', http.post('/api/album-choice', select, headers).code
    assert_equal 'Manual title', @station.snapshot[:drives].first[:display_title]
    title = { id: row['job_id'], name: 'Blüte: Live', preview: true }
    preview = http.post('/api/title', JSON.generate(title), headers)
    assert_equal 'Blüte - Live', JSON.parse(preview.body)['name']
    assert_equal 'Manual title', @station.snapshot[:drives].first[:display_title]
    assert_equal '422', http.post('/api/title', JSON.generate(title.merge(name: '../bad')), headers).code
    assert_equal '200', http.post('/api/title', JSON.generate(title.merge(preview: false)), headers).code
    assert_equal '200', http.post('/api/album-choice', JSON.generate(id: album_id, choice: 'cue'), headers).code
    current = @station.snapshot[:drives].first
    assert_equal 'Blüte: Live', current[:display_title]
    assert_equal 'Blüte - Live', current[:output_name]
    @station.rename(row['job_id'], 'Just a folder', preview: false)
    assert_equal 'Blüte: Live', @station.snapshot[:drives].first[:media_title]
    assert_equal 'Blüte: Live', @station.snapshot[:drives].first[:display_title]
    assert_equal 'Just a folder', @station.snapshot[:drives].first[:output_name]
    assert_equal row['label'], @station.snapshot[:drives].first[:label]
    body = JSON.generate(id: row['audio_choice']['id'], choice: 'majority')
    assert_equal '422', http.post('/api/audio-choice', body.sub('majority', 'other'), headers).code
    assert_equal '200', http.post('/api/audio-choice', body, headers).code
    assert_equal '422', http.post('/api/audio-choice', body, headers).code
    Timeout.timeout(4) { sleep 0.02 until @station.journal.jobs.any? }
    assert_equal 'majority', @station.journal.jobs.first[:message]
    assert_equal '422', http.post('/api/album-choice', select, headers).code
    assert_equal '422', http.post('/api/title', JSON.generate(title.merge(preview: false)), headers).code
    backup = JSON.parse(@station.export_backup(history: true, logs: false))
    @station.delete_records('history', 'all')
    review = @station.preview_backup(backup, local: true)
    @station.restore_backup(review[:token], local: true)
    history = JSON.parse(http.get('/api/history').body).first
    refute history.key?('audio_report')
    recent = JSON.parse(http.get('/api/jobs').body).fetch('drive_rips').first
    assert_equal history.fetch('report_id'), recent.fetch('report_id')
    refute recent.key?('audio_report')
    refute recent.key?('log_id')
    assert_includes http.get("/api/audio-reports/#{history['report_id']}").body, 'CUETools sample'
  end
end
