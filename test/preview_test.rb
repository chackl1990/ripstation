# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../app/rip'
require_relative 'sparse_pgs'

# A small synthetic playlist with a nonzero media clock. Each M2TS has a
# deliberately invalid suffix after its permitted packet range.
class PreviewTest < Minitest::Test
  include RipStation
  START = 600 * 45_000
  STOP = START + 720 * 45_000

  def setup
    @root = Dir.mktmpdir('3D test ')
    @bd = File.join(@root, 'BDMV')
    %w[PLAYLIST CLIPINF STREAM].each { |name| FileUtils.mkdir_p(File.join(@bd, name)) }
    @cfg = DEFAULTS.merge('paths' => { 'bluray_3d_mkv' => @root }, 'bd3d_test' => true,
                          'video_formats' => { 'bluray_3d' => 'mkv' }, 'bd3d_codec' => 'h265', 'sbs' => 'full')
    @disc = { letter: 'Z', kind: 'bluray_3d', root: @root, label: 'Feature' }
    @tools = { mvc: File.join(@root, 'fixture.dll'), ffprobe: 'probe', ffmpeg: 'encode' }
    File.write(@tools[:mvc], 'fixture')
    @index = BlurayIndex.new(@root, -> { false })
    playlist
    clip('00010', 0x1011, 7)
    clip('00011', 0x1012, 5)
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def playlist
    data = "\0".b * 256
    data[0, 20] = ['MPLS0200', 64, 0, 160].pack('a8N3')
    data.setbyte(56, 16) # right eye first
    data[70, 2] = [1].pack('n')
    data[74, 11] = [60, '00010M2TS'].pack('na9')
    data[88, 8] = [START, STOP].pack('N2')
    data[124, 7] = [3, 1, 0x1011, 2, 0x1b, 0x62].pack('CCnCCC')
    data.setbyte(171, 1)
    data[172, 8] = [2, 2, 32].pack('nnN')
    data[196, 6] = [1, 40].pack('nN')
    data.setbyte(203, 8)
    data.setbyte(207, 1)
    data[208, 11] = [28, '00011M2TS'].pack('na9')
    data[224, 8] = [START, STOP].pack('N2')
    File.binwrite(File.join(@bd, 'PLAYLIST', '00001.mpls'), data)
  end

  def clip(id, pid, packets, second = 599)
    data = "\0".b * 256
    data[0, 12] = ['HDMV0200', 80].pack('a8N')
    data[56, 4] = [12].pack('N')
    data.setbyte(85, 1)
    data.setbyte(90, 1)
    data[98, 8] = [START, STOP].pack('N2')
    if pid == 0x1012
      data[24, 4] = [112].pack('N')
      data.setbyte(123, 1)
      data[124, 8] = [2, 6, 48].pack('nnN')
    else
      data[16, 4] = [160].pack('N')
    end
    data.setbyte(167, 1)
    data[168, 12] = [pid, 0, (1 << 18) | 2, 16].pack('nnNN')
    pts = START + second * 45_000
    points = [pts, START + 600 * 45_000].map.with_index { |t, i| ((t >> 8 & 2047) << 17) | (packets + i) }
    data[182, 20] = [12, pts >> 18, 0, *points].pack('N5')
    File.binwrite(File.join(@bd, 'CLIPINF', "#{id}.clpi"), data)
    packet = [0, 0x47, 0x4000 | pid, 0x10].pack('NCnC') + "\0\0\1\xe0\0\0\x80\0\0".b + 'v' * 175
    File.binwrite(File.join(@bd, 'STREAM', "#{id}.m2ts"), packet * packets + "\0" * ((12 - packets) * 192))
  end

  def job
    Task.new(@tools, @disc, @cfg, -> { false }, ->(_) {}) { |_| }
  end

  def test_video_profiles_and_hardware_checks_use_the_same_codec_and_quality
    settings = Settings.new(@root)
    %w[cpu qsv nvenc amf].product(%w[h264 h265], %w[half full]).each do |encoder, codec, layout|
      spec = BD3D::ENCODERS.fetch(encoder)
      cfg = settings.validate('bd3d_encoder' => encoder, 'bd3d_codec' => codec, 'sbs' => layout,
                              'bd3d_preset' => 'quality', 'bd3d_quality' => 'custom', spec[:field] => 15)
      args = BD3D.video_args(cfg)
      flag = { 'cpu' => '-crf', 'qsv' => '-global_quality:v', 'nvenc' => '-cq', 'amf' => '-qvbr_quality_level' }.fetch(encoder)
      expected = encoder == 'cpu' ? { 'h264' => 'libx264', 'h265' => 'libx265' }.fetch(codec) : "#{codec == 'h265' ? 'hevc' : 'h264'}_#{encoder}"
      assert_equal expected, args.fetch(args.index('-c:v') + 1)
      assert_equal '15', args.fetch(args.index(flag) + 1)
      assert_includes BD3D.profile(cfg), "#{spec[:name]} · #{spec[:unit]} 15 · Quality"
      assert_includes args, encoder == 'cpu' ? 'yuv420p' : 'nv12'
      refute_includes args, '-crf' unless encoder == 'cpu'
      check = BD3D.probe_args('ffmpeg', cfg)
      assert_equal args, check[check.index('-pix_fmt')...-3]
      assert_includes check, "color=size=#{layout == 'full' ? 3840 : 1920}x1080:rate=24000/1001"
      assert_includes check, 'qsv=qs:hw_any,child_device_type=d3d11va' if encoder == 'qsv'
      assert_includes args, 'p6' if encoder == 'nvenc'
      assert_includes args, '-preanalysis' if encoder == 'amf'
    end
    %w[bd3d_encoder bd3d_preset].each { |field| assert_raises(Problem) { settings.validate(field => 'auto') } }
    BD3D::ENCODERS.each_value do |spec|
      [0, 52, 1.5, '20'].each { |bad| assert_raises(Problem) { settings.validate(spec[:field] => bad) } }
    end
  end

  def test_qsv_compatibility_is_optional_and_uses_the_source_frame_rate
    intel = @cfg.merge('bd3d_encoder' => 'qsv')
    refute_includes BD3D.video_args(intel), '-forced_idr'
    cfg = intel.merge('bd3d_qsv_compat' => true)
    assert_includes BD3D.profile(cfg), 'IDR 2 s'
    assert_includes BD3D.video_args(cfg), 'expr:gte(n,n_forced*48)'
    args = BD3D.probe_args('ffmpeg', cfg, fps: [25, 1])
    assert_equal '50', args[args.index('-g:v') + 1]
    assert_includes args, 'expr:gte(n,n_forced*50)'
    assert_equal '1', args[args.index('-forced_idr') + 1]
    refute_includes BD3D.video_args(cfg.merge('bd3d_codec' => 'h264')), '-forced_idr'
    refute_includes BD3D.video_args(cfg.merge('bd3d_encoder' => 'nvenc')), '-g:v'
  end

  def test_keyframe_check_on_short_and_long_hevc_intervals
    @tools[:ffprobe] = ENV.fetch('FFPROBE', 'ffprobe')
    messages = []
    worker = Task.new(@tools, @disc, @cfg, -> { false }, ->(msg) { messages << msg })
    [48, 248].each do |interval|
      file = File.join(@root, "clip-#{interval}.mkv")
      assert system(ENV.fetch('FFMPEG', 'ffmpeg'), '-v', 'error', '-f', 'lavfi', '-i',
                    'color=size=96x64:rate=24000/1001:duration=12', '-c:v', 'libx265', '-preset', 'ultrafast',
                    '-x265-params', 'pools=none:log-level=error', '-g:v', interval.to_s, '-flags:v', '+cgop',
                    '-force_key_frames:v', "expr:gte(n,n_forced*#{interval})", file)
      if interval == 48
        worker.check_qsv_keyframes(@root, file)
        assert_includes messages.last, '2.002 s'
      else
        failure = assert_raises(EncoderError) { worker.check_qsv_keyframes(@root, file) }
        assert_includes failure.message, '10.344 s'
      end
    end
  end

  def test_packet_order_rejects_late_video_even_with_good_keyframe_timestamps
    worker = job
    packets = "0,0.000\n1,0.000\n1,0.032\n0,0.167\n0,0.083\n0,0.042\n2,51.677\n"
    worker.define_singleton_method(:execute) { |*, **| packets }
    tracks = [{ type: 'audio' }, { type: 'subtitle' }]
    worker.check_stereo_start(@root, 'clip.mkv', tracks)
    packets = "0,0.000\n1,48.158\n0,0.167\n"
    error = assert_raises(EncoderError) { worker.check_stereo_start(@root, 'clip.mkv', tracks) }
    assert_includes error.message, 'Audio written 48.158 s ahead'
    packets = "1,0.000\n1,0.032\n"
    assert_raises(EncoderError) { worker.check_stereo_start(@root, 'clip.mkv', tracks) }
  end

  def test_late_backward_jump_stops_publication_even_after_ffmpeg_exits_cleanly
    log = JobLog.new(@root, "Z-#{'f' * 24}")
    worker = job
    worker.instance_variable_set(:@job_log, log)
    worker.define_singleton_method(:execute) do |argv, _, **|
      if argv.last.end_with?('m2ts')
        JSON.generate(streams: [{ codec_name: 'h264', id: '0x1011', width: 1920, height: 1080 }])
      else
        File.write(argv.last, 'incomplete')
        log.feed('[matroska @ 1] [warning] Starting new cluster due to back')
        log.feed("ward timestamp jump in stream 0: timestamp 167 ms\n")
        log.feed("progress=end\n", final: true)
      end
    end
    assert_includes assert_raises(EncoderError) { worker.run }.message, 'timestamp jump'
    assert_empty Dir.glob(File.join(@root, '*.{mkv,partial}'))
  end

  def test_probe_hint_stays_in_job_log_without_hiding_the_output_error
    log = JobLog.new(@root, "Z-#{'c' * 24}")
    path = '\\\\NAS\Videos/Video-Folder1-abcd01234567.partial/title_t00.3D.SBS.mkv'
    warning = "Consider increasing the value for the 'analyzeduration' (0) and 'probesize' (5000000) options"
    cause = "Error opening output #{path}: No such file or directory"
    raw = "[in#3/concat @ 00af] [warning] Subtitle: hdmv_pgs_subtitle: unspecified size\r\n#{warning}\r\n" \
          "[out#0/matroska @ 00ef] [fatal] #{cause}\r\n[error] Error opening output file #{path}.\r\n" \
          "[fatal] Error opening output files: No such file or directory"
    parsed = log.feed(raw.b.byteslice(0, 100)) + log.feed(raw.b.byteslice(100..), final: true)
    assert_equal cause, BD3D.error_text(parsed)
    assert_equal cause, BD3D.error_text(raw)
    assert_includes JobLog.tail(JobLog.paths(@root, 'Z')), warning
    assert_equal 'Error creating a MFX session: -9.', BD3D.error_text("#{warning}\n[hevc_qsv @ 123] Error creating a MFX session: -9.")
  end

  def test_corrupt_input_packet_takes_priority_over_bluray_timestamp_diagnostics
    log = JobLog.new(@root, "Y-#{'f' * 24}")
    raw = <<~TEXT
      ../src/libbluray/bluray.c:302: 00000.m2ts: no timestamp for SPN 0 (got 0).
      [in#0/mpegts @ 0abc] [warning] Packet corrupt (stream = 0, dts = 383321250).
      [in#0/mpegts @ 0abc] [fatal] corrupt input packet in stream 0
      [in#0/mpegts @ 0abc] [error] Task finished with error: Invalid data found when processing input
    TEXT
    assert_equal 'Corrupt input packet in stream 0', BD3D.error_text(log.feed(raw, final: true))
    assert_equal 'Corrupt input packet in stream 12', BD3D.error_text(raw.sub('in stream 0', 'in stream 12'))
    assert_includes JobLog.tail(JobLog.paths(@root, 'Y')), 'no timestamp for SPN 0'
  end

  def test_missing_work_folder_at_ffmpeg_open_reuses_the_local_views
    @cfg['bd3d_test'] = false
    clip('00010', 0x1011, 12)
    clip('00011', 0x1012, 12)
    events = []
    messages = []
    worker = Task.new(@tools, @disc, @cfg, -> { false }, ->(msg) { messages << msg }) { |_| }
    worker.define_singleton_method(:read_title) do |*args|
      events << :read
      super(*args)
    end
    worker.define_singleton_method(:wait_with_cancel) { |seconds| events << seconds }
    worker.define_singleton_method(:execute) do |args, dir, error_text: nil, **|
      file = args.last
      if file.end_with?('m2ts')
        events << :probe
        JSON.generate(streams: [{ codec_name: 'h264', id: '0x1011', width: 1920, height: 1080 }])
      elsif args.first == 'encode'
        events << :encode
        raise 'Missing local streams' unless %w[0.264 0.mvc 0.m2ts].all? { |name| File.size?(File.join(dir, name)) }
        if events.count(:encode) == 1
          Dir.rmdir(File.dirname(file))
          detail = error_text.call("[out#0/matroska @ 0abc] Error opening output #{file}: No such file or directory\n")
          raise Problem, "ffmpeg.exe failed (exit 1) · #{detail}"
        end
        File.write(file, 'verified')
      else
        events << :verify
        video = { codec_name: 'hevc', width: 3840, height: 1080, tags: { stereo_mode: 'left_right', DURATION: '00:12:00.000' } }
        JSON.generate(streams: [video], format: { duration: '720' })
      end
    end
    result = worker.run
    assert_equal %i[read probe encode] + [5, :encode, :verify, :verify], events
    assert_equal 'verified', File.read(File.join(result[:path], 'Feature_t00.3D.SBS.mkv'))
    assert messages.any? { |msg| msg.include?('Retrying MKV output 1 of 1 in 5 seconds') }
    assert messages.any? { |msg| msg.include?('Restored missing MKV work folder') }
  end

  def test_missing_folder_with_verified_titles_is_never_recreated
    worker = job
    folder = File.join(@root, 'Video-Z-abcd01234567.partial')
    worker.instance_variable_set(:@partial, folder)
    worker.instance_variable_set(:@verified_stereo, true)
    waits = []
    worker.define_singleton_method(:wait_with_cancel) { |seconds| waits << seconds }
    error = assert_raises(EncoderError) { worker.with_stereo_output(File.join(folder, 'next.mkv')) { flunk 'Unexpected encode' } }
    assert_includes error.message, folder
    assert_equal [5], waits
    refute File.exist?(folder)
  end

  def test_retry_only_applies_to_temporary_failures_opening_this_output
    worker = job
    file = File.join(@root, 'clip.mkv')
    waits = []
    worker.define_singleton_method(:wait_with_cancel) { |seconds| waits << seconds }
    ["Error opening input 0.m2ts: No such file or directory",
     "Error opening output #{file}: Permission denied",
     "Error opening output #{file}: No space left on device",
     'Error writing trailer: Input/output error'].each do |cause|
      error = assert_raises(EncoderError) do
        worker.with_stereo_output(file) { |describe| raise Problem, describe.call(cause) }
      end
      assert_includes error.message, cause
    end
    @cfg['retries'] = 0
    assert_raises(EncoderError) do
      worker.with_stereo_output(file) { |describe| raise Problem, describe.call("Error opening output #{file}: No such file or directory") }
    end
    assert_empty waits
  end

  def test_cancel_during_output_retry_stops_before_a_second_launch
    worker = job
    file = File.join(@root, 'clip.mkv')
    calls = 0
    worker.define_singleton_method(:wait_with_cancel) { |_| raise Cancelled }
    assert_raises(Cancelled) do
      worker.with_stereo_output(file) do |describe|
        calls += 1
        raise Problem, describe.call("Error opening output #{file}: Connection timed out")
      end
    end
    assert_equal 1, calls
  end

  def test_existing_preview_that_appears_during_retry_is_preserved
    worker = job
    path = nil
    worker.define_singleton_method(:wait_with_cancel) { |_| File.write(path, 'existing') }
    worker.define_singleton_method(:execute) do |args, _, error_text: nil, **|
      if args.first == 'probe'
        JSON.generate(streams: [{ codec_name: 'h264', id: '0x1011', width: 1920, height: 1080 }])
      else
        path = args.last
        raise Problem, error_text.call("Error opening output #{path}: Input/output error")
      end
    end
    assert_raises(Conflict) { worker.run }
    assert_equal 'existing', File.read(path)
  end

  def test_real_mux_with_late_pgs_and_four_audio_tracks
    @tools.merge!(ffmpeg: ENV.fetch('FFMPEG', 'ffmpeg'), ffprobe: ENV.fetch('FFPROBE', 'ffprobe'))
    SparsePGS.build(@tools[:ffmpeg], File.join(@root, '0.m2ts'), seconds: 60, size: '160x96')
    @cfg['bd3d_codec'] = 'h264'
    log = JobLog.new(@root, "Z-#{'a' * 24}")
    worker = Task.new(@tools, @disc, @cfg, -> { false }, ->(_) {}, job_log: log)
    # Replace only the Windows-only AviSynth input. Run the real concat
    # demuxers, encoder, Matroska writer and probe on the CPU.
    worker.define_singleton_method(:execute) do |argv, dir, **opts, &block|
      if (i = argv.index('stereo.avs'))
        argv[i - 3, 4] = %w[-f lavfi -i color=size=320x96:rate=24:duration=59]
      end
      super(argv, dir, **opts, &block)
    end
    video = worker.stereo_info(@root, '0.m2ts')['streams'].first
    start = (Float(video.fetch('start_time')) * BlurayIndex::CLOCK).round
    plan = BlurayIndex::Plan.new('sample', false, [24, 1], [], 59, [0], SparsePGS::LANGUAGES,
                                 [[start, start + 59 * BlurayIndex::CLOCK, start]])
    file = File.join(@root, 'clip.mkv')
    worker.encode_title(@root, plan, file, ->(*) {}, limit: 60)
    streams = worker.stereo_info(@root, file).fetch('streams')
    assert_equal ['h264', *(['ac3'] * 4), *(['hdmv_pgs_subtitle'] * 3)], streams.map { |s| s['codec_name'] }
    assert_equal SparsePGS::LANGUAGES.values, streams.drop(1).map { |s| s.dig('tags', 'language') }
    refute log.timestamp_jump
    output = worker.execute([@tools[:ffprobe], '-v', 'error', '-select_streams', 's:1', '-show_entries',
                             'packet=pts_time', '-of', 'csv=p=0', file], @root, quiet: true, &:bytesize)
    assert_in_delta 51.67, output.to_f, 0.1
  end

  def fake_ffmpeg(body)
    @tools[:ffmpeg] = File.join(@root, 'test encoder')
    File.write(@tools[:ffmpeg], "#!#{RbConfig.ruby}\n" + body)
    File.chmod(0o755, @tools[:ffmpeg])
  end

  def test_missing_gpu_fails_before_reading_without_trying_a_second_encoder
    fake_ffmpeg(<<~'RUBY')
      File.open(__FILE__ + '.runs', 'a') { |f| f.puts ARGV.join(' ') }
      warn '[hevc_nvenc @ 0000f] Cannot load nvcuda.dll'
      abort 'Nothing was written into output file'
    RUBY
    @cfg['bd3d_encoder'] = 'nvenc'
    [true, false].each do |preview|
      @cfg['bd3d_test'] = preview
      worker = job
      worker.define_singleton_method(:read_clip) { |*| raise 'Must not read any video' }
      error = assert_raises(EncoderError) { worker.run }
      assert_includes error.message, 'NVIDIA NVENC'
      assert_includes error.message, 'Cannot load nvcuda.dll'
      refute_includes error.message, 'Nothing was written'
      assert_empty Dir.glob(File.join(@root, '*.{iso,mkv,partial}'))
    end
    calls = File.readlines(@tools[:ffmpeg] + '.runs')
    assert_equal 2, calls.length
    calls.each do |line|
      assert_includes line, '-c:v hevc_nvenc'
      assert_includes line, '3840x1080:rate=24/1'
      refute_includes line, 'libx'
    end
  end

  def test_encoder_failure_after_successful_check_stops_the_job
    fake_ffmpeg("abort 'Wrong check' unless ARGV.include?('hevc_amf')")
    @cfg['bd3d_encoder'] = 'amf'
    worker = job
    commands = []
    updates = []
    worker.instance_variable_set(:@progress, ->(data) { updates << data })
    worker.define_singleton_method(:execute) do |argv, dir, **, &report|
      if argv.last.end_with?('m2ts')
        JSON.generate(streams: [{ codec_name: 'h264', id: '0x1011', width: 1920, height: 1080 }])
      else
        commands << argv
        raise 'Wrong thread selection' unless File.read(File.join(dir, 'stereo.avs')).include?('threads=-1')
        report.call("frame=1\nout_time_us=51677000\nfps=48.25\nspeed=8.58x\n")
        File.write(argv.last, 'incomplete')
        raise Problem, 'Hardware session failed'
      end
    end
    error = assert_raises(EncoderError) { worker.run }
    assert_match(/AMD AMF.*Hardware session failed/, error.message)
    assert_equal 1, commands.size
    assert_includes commands.first, 'hevc_amf'
    assert_includes commands.first, 'stereo_mode=left_right'
    assert_equal '600', commands.first.fetch(commands.first.index('-t') + 1)
    assert_match(/48\.\d fps · 2.01×/, updates.last[:encoding_rate])
    assert_in_delta 30, updates.last[:percent], 0.1
    assert_equal 1, updates.last[:position]
    assert_equal 599 * 24, updates.find { |u| u.dig(:timing, :kind) == :encode_3d }.dig(:timing, :total)
    assert_empty Dir.glob(File.join(@root, '*.{iso,mkv,partial}'))
  end

  def test_gpu_memory_limit_validates_and_survives_reload
    settings = Settings.new(@root)
    assert_equal 8, settings.current['bd3d_memory_gb']
    [0, 8, 13, 1024].each do |gb|
      settings.save('bd3d_memory_gb' => gb)
      assert_equal gb, Settings.new(@root).current['bd3d_memory_gb']
    end
    [-1, 1025, 1.2, '8', true].each do |value|
      assert_raises(Problem) { settings.save('bd3d_memory_gb' => value) }
    end
    assert_includes BD3D.error_text("PGS warning\n[hevc_qsv] Error allocating the output packet\n"), 'memory'
  end

  # Assemble an actual MPLS with more than one paired play item. A loop
  # must be discarded even if its CLPI and transport streams are missing.
  def paired_playlist(name, items)
    src = File.binread(File.join(@bd, 'PLAYLIST', '00001.mpls'))
    main = src[0, 74]
    main[70, 2] = [items.size].pack('n')
    ext = src[160, 48]
    ext.setbyte(47, items.size)
    ext[38, 4] = [6 + items.size * 30].pack('N')
    items.each_with_index do |(base, eye, start, finish), i|
      left = src[74, 62]
      right = src[208, 30]
      left[2, 5] = base
      right[2, 5] = eye
      left[14, 8] = right[16, 8] = [start, finish].pack('N2')
      right[24, 2] = [i].pack('n')
      main << left
      ext << right
    end
    main[16, 4] = [main.size].pack('N')
    File.binwrite(File.join(@bd, 'PLAYLIST', name), main + ext)
  end

  def test_loops_removed_before_resolving_clips_for_full_and_limited_encodes
    a = ['99998', '99999', START, START + 30 * BlurayIndex::CLOCK]
    b = ['99996', '99997', START, START + 45 * BlurayIndex::CLOCK]
    paired_playlist('00002.mpls', [a] * 151)
    paired_playlist('00003.mpls', [a, b] * 30)
    loops, messages = [], []
    plans = @index.full_plans(10, excluded: loops) { |msg| messages << msg }
    assert_equal ['00001.mpls'], plans.map(&:title)
    assert_equal [151, 30], loops.map { |row| row[:repetitions] }
    assert_equal [151, 60], loops.map { |row| row[:segments] }
    assert_equal '00001.mpls', @index.plan(10) { |msg| messages << msg }.title
    assert_equal 4, messages.grep(/Loop/).size
    File.unlink(File.join(@bd, 'PLAYLIST', '00001.mpls'))
    @cfg['bd3d_test'] = false
    result = job.run
    assert_equal 'completed', result[:state]
    assert_nil result[:path]
    assert_empty Dir.glob(File.join(@root, '*.partial'))
    assert_raises(Problem) { @index.plan }
  end

  def test_repeated_timing_or_partial_repeats_are_not_loops
    a = ['00010', '00011', START, START + 60 * BlurayIndex::CLOCK]
    b = ['00010', '00011', START + 60 * BlurayIndex::CLOCK, START + 120 * BlurayIndex::CLOCK]
    paired_playlist('00002.mpls', [a] * 10 + [b])
    paired_playlist('00003.mpls', [a, b] * 2)
    clip('00012', 0x1012, 5)
    paired_playlist('00004.mpls', [a] * 10 + [a.dup.tap { |item| item[1] = '00012' }])
    assert_equal %w[00001.mpls 00002.mpls 00003.mpls 00004.mpls], @index.full_plans(0).map(&:title)
  end

  def full_task
    @cfg['bd3d_test'] = false
    [11, 10].each_with_index do |minutes, i|
      paired_playlist("0000#{i + 2}.mpls", [['00010', '00011', START, START + minutes * 60 * BlurayIndex::CLOCK]])
    end
    worker = job
    worker.define_singleton_method(:read_title) { |*, **| }
    worker
  end

  def test_failed_title_does_not_discard_successes_or_poison_next_timestamp_check
    @cfg['keep_partial'] = true
    log = JobLog.new(@root, "Z-#{'e' * 24}")
    worker = full_task
    worker.instance_variable_set(:@job_log, log)
    worker.define_singleton_method(:encode_title) do |_, plan, file, *, **|
      raise 'Leaked timestamp warning' if log.timestamp_jump
      File.write(file, plan.title)
      if plan.title == '00002.mpls'
        log.feed("[warning] Starting new cluster due to backward timestamp jump\n")
        raise EncoderError, 'Cannot allocate memory'
      end
    end
    result = worker.run
    assert_equal 'completed', result[:state]
    assert result[:stereo_warning]
    assert_includes result[:message], '1 failed'
    assert_equal 20, result[:bytes]
    assert_equal %w[Feature_t00.3D.SBS.mkv Feature_t02.3D.SBS.mkv].push(VideoVerification::FILE).sort, Dir.children(result[:path]).sort
    assert_empty Dir.glob(File.join(@root, '*.partial'))
  end

  def test_future_title_toggle_has_no_effect_on_started_work
    worker = full_task
    titles = nil
    updates = []
    worker.instance_variable_set(:@progress, lambda do |data|
      titles ||= data[:stereo_titles]
      updates << data if data[:percent]
    end)
    worker.define_singleton_method(:encode_title) do |_, plan, file, report, **|
      if plan.title == '00001.mpls'
        report.call('Encoding 3D', 0.5, 0, timing: { kind: :encode_3d, total: plan.frames })
        titles.select('00002.mpls', false)
        titles.select('00003.mpls', false)
        report.call('Encoding 3D', 0.5, 0)
        titles.select('00003.mpls', true)
        report.call('Encoding 3D', 0.5, 0)
      end
      File.write(file, plan.title)
    end
    result = worker.run
    # These synthetic titles contain the playlist name instead of MKV bytes.
    assert result[:stereo_warning]
    assert_includes result[:video_report], 'Timing check unavailable'
    assert_in_delta 50 * 12.0 / 33, updates.first[:percent]
    assert_in_delta 50, updates[1][:percent]
    assert_in_delta 50 * 12.0 / 22, updates.last[:percent]
    assert_equal 10 * 60 * 24, updates.last.dig(:remaining_work, :encode_3d)
    assert_equal %w[completed skipped completed], titles.snapshot.map { |r| r[:state] }
    assert_raises(Problem) { titles.select('00002.mpls', true) }
    assert_equal %w[Feature_t00.3D.SBS.mkv Feature_t02.3D.SBS.mkv].push(VideoVerification::FILE).sort, Dir.children(result[:path]).sort
  end

  def test_missing_clip_is_a_warning_when_other_titles_succeed
    worker = full_task
    paired_playlist('00002.mpls', [['99999', '99998', START, STOP]])
    worker.define_singleton_method(:encode_title) { |_, plan, file, *, **| File.write(file, plan.title) }
    result = worker.run
    assert result[:stereo_warning]
    assert_equal 3, Dir.children(result[:path]).size
    assert_includes result[:message], '1 failed'
  end

  def test_all_failed_attempts_remove_partial_mkvs_even_when_retention_is_enabled
    @cfg['keep_partial'] = true
    worker = full_task
    attempts = []
    worker.define_singleton_method(:encode_title) do |_, plan, file, *, **|
      attempts << plan.title
      File.write(file, 'invalid')
      raise Problem, 'Missing subtitle'
    end
    assert_includes assert_raises(EncoderError) { worker.run }.message, 'All 3 attempted'
    assert_equal 3, attempts.size
    assert_empty Dir.glob(File.join(@root, '*.{partial,mkv}'))
    refute File.exist?(File.join(@root, 'Feature'))
  end

  def test_cancel_keeps_verified_mkv_and_removes_current_one_without_starting_next
    worker = full_task
    worker.define_singleton_method(:encode_title) do |_, plan, file, *, **|
      File.write(file, plan.title)
      raise Cancelled, 'Cancelled by operator' if plan.title == '00002.mpls'
    end
    assert_raises(Cancelled) { worker.run }
    partial = Dir.glob(File.join(@root, '*.partial')).fetch(0)
    assert_equal ['title_t00.3D.SBS.mkv'], Dir.children(partial)
    assert_equal '00001.mpls', File.read(File.join(partial, Dir.children(partial).first))
  end

  def test_skip_during_3d_read_continues_with_next_selected_title
    worker = full_task
    titles = nil
    worker.instance_variable_set(:@progress, ->(data) { titles ||= data[:stereo_titles] })
    staged = []
    worker.define_singleton_method(:read_title) do |dir, plan, _report|
      staged << dir
      next unless plan.title == '00002.mpls'
      File.write(File.join(dir, '0.mvc'), 'partial view')
      titles.skip(plan.title)
      check!
    end
    worker.define_singleton_method(:encode_title) { |_, plan, file, *, **| File.write(file, plan.title) }
    result = worker.run
    assert_equal 'completed', result[:state]
    # These synthetic titles contain the playlist name instead of MKV bytes.
    assert result[:stereo_warning]
    assert_includes result[:video_report], 'Timing check unavailable'
    assert_equal %w[completed skipped completed], titles.snapshot.map { |t| t[:state] }
    assert_equal %w[Feature_t00.3D.SBS.mkv Feature_t02.3D.SBS.mkv].push(VideoVerification::FILE).sort, Dir.children(result[:path]).sort
    assert_equal 3, staged.size
    refute staged.any? { |dir| File.exist?(dir) }
  end

  def test_skip_at_verification_removes_only_the_unverified_title
    @cfg['keep_partial'] = true
    worker = full_task
    titles = nil
    worker.instance_variable_set(:@progress, ->(data) { titles ||= data[:stereo_titles] })
    worker.define_singleton_method(:encode_title) do |_, plan, file, *, **|
      File.write(file, plan.title)
      if plan.title == '00002.mpls'
        titles.select('00003.mpls', false)
        titles.skip(plan.title)
      end
    end
    result = worker.run
    assert_equal 'completed', result[:state]
    assert_equal 10, result[:bytes]
    assert_equal %w[completed skipped skipped], titles.snapshot.map { |t| t[:state] }
    assert_equal ['Feature_t00.3D.SBS.mkv'].push(VideoVerification::FILE).sort, Dir.children(result[:path]).sort
    assert_raises(Problem) { titles.skip('00001.mpls') }
    assert_empty Dir.glob(File.join(@root, '*.partial'))
  end

  def test_publish_failure_retains_all_verified_titles_without_retry
    worker = full_task
    worker.define_singleton_method(:encode_title) { |_, plan, file, *, **| File.write(file, plan.title) }
    worker.define_singleton_method(:finish_output) { |*| raise Errno::EACCES }
    error = assert_raises(EncoderError) { worker.run }
    partial = Dir.glob(File.join(@root, '*.partial')).fetch(0)
    assert_includes error.message, partial
    assert_equal 3, Dir.children(partial).size
  end

  def test_full_plans_keep_distinct_chapter_lists_and_filter_duplicates_and_short_titles
    dir = File.join(@bd, 'PLAYLIST')
    data = File.binread(File.join(dir, '00001.mpls'))
    data[12, 4] = [256].pack('N')
    data << [30, 2].pack('Nn')
    [START, START + 60 * BlurayIndex::CLOCK].each { |tick| data << [1, 0, tick, 0xffff, 0].pack('nnNnN') }
    File.binwrite(File.join(dir, '00002.mpls'), data)
    File.binwrite(File.join(dir, '00003.mpls'), data)
    plans = @index.full_plans(12)
    assert_equal %w[00001.mpls 00002.mpls], plans.map(&:title)
    assert_equal [0, 60 * BlurayIndex::CLOCK], plans.last.chapters
    assert_equal [[START, STOP, START]], plans.last.timeline
    assert_equal 720, plans.last.seconds
    assert_equal [12 * 192, 12 * 192], plans.last.pairs.first.map(&:bytes)
    assert_raises(Problem) { @index.full_plans(13) }
  end

  def test_full_3d_rip_from_folder
    @disc.merge!(folder: @root, letter: 'Folder1', batch_id: 'folder')
    check_full_encode
  end

  def test_full_automatic_rip_keeps_all_audio_pgs_and_chapters_for_every_title
    check_full_encode
  end

  def check_full_encode
    @cfg['bd3d_test'] = false
    clip('00010', 0x1011, 12)
    clip('00011', 0x1012, 12)
    dir = File.join(@bd, 'PLAYLIST')
    data = File.binread(File.join(dir, '00001.mpls'))
    data[12, 4] = [256].pack('N')
    data << [16, 1, 1, 0, START, 0xffff, 0].pack('NnnnNnN')
    File.binwrite(File.join(dir, '00001.mpls'), data)
    data.setbyte(56, 0)
    File.binwrite(File.join(dir, '00002.mpls'), data)
    calls = []
    worker = job
    worker.instance_variable_set(:@final_name, -> { 'Sample (2024)' })
    updates = []
    worker.instance_variable_set(:@progress, ->(data) { updates << data })
    tracks = %w[ac3 dts hdmv_pgs_subtitle hdmv_pgs_subtitle].map.with_index do |codec, index|
      { index: index + 1, codec_type: index < 2 ? 'audio' : 'subtitle', codec_name: codec,
        id: "0x#{index < 2 ? '11' : '12'}0#{index % 2}", tags: { language: index.even? ? 'deu' : 'eng' } }
    end
    worker.define_singleton_method(:execute) do |argv, cwd, **|
      if argv.first == 'encode'
        calls << argv
        raise 'Missing AVC' unless File.size(File.join(cwd, '0.264')) == 175 * 12
        raise 'Missing MVC' unless File.size(File.join(cwd, '0.mvc')) == 175 * 12
        raise 'Missing chapters' unless File.read(File.join(cwd, 'chapters.txt')).include?("START=0\nEND=#{STOP - START}")
        raise 'Missing eye order' unless File.read(File.join(cwd, 'stereo.avs')).include?("swaplr=#{calls.size == 1}")
        File.write(argv.last, '3D output')
      elsif argv.include?('-read_intervals')
        "0,0.000\n1,0.000\n2,0.020\n"
      elsif argv.last.end_with?('m2ts')
        JSON.generate(streams: [{ codec_name: 'h264', id: '0x1011', width: 1920, height: 1080 }, *tracks])
      else
        video = { codec_name: 'hevc', width: 3840, height: 1080, tags: { stereo_mode: 'left_right', DURATION: '00:12:00.000' } }
        JSON.generate(streams: [video, *tracks], chapters: [{ start_time: '0' }], format: { duration: '720' })
      end
    end
    result = worker.run
    assert_equal 'completed', result[:state]
    assert_equal ['Sample (2024)_t00.3D.SBS.mkv', 'Sample (2024)_t01.3D.SBS.mkv'].push(VideoVerification::FILE).sort, Dir.children(result[:path]).sort
    steps = updates.filter_map { |u| u[:timing] }
    assert_equal %i[read_3d encode_3d read_3d encode_3d], steps.map { |step| step[:kind] }
    assert_equal({ read_3d: 24 * 192, encode_3d: 720 * 24 }, steps[1][:later])
    assert_equal({ read_3d: 0, encode_3d: 0 }, steps.last[:later])
    refute updates.any? { |u| u[:eta] }
    assert_equal 2, calls.length
    calls.each do |argv|
      assert_equal %w[0:v:0 1:1 1:2 3:3 3:4], argv.each_cons(2).filter_map { |flag, value| value if flag == '-map' }
      assert_equal 2, argv.count('tracks.ffconcat')
      refute_includes argv, '-max_interleave_delta'
      refute_includes argv, '-t'
      assert_equal '2', argv[argv.index('-map_chapters') + 1]
      assert_equal 'copy', argv[argv.index('-c:s') + 1]
      assert_equal 'copy', argv[argv.index('-c:a') + 1]
    end
  end

  def test_no_publication_when_a_3d_subtitle_is_missing_or_video_ends_early
    @cfg['bd3d_test'] = false
    clip('00010', 0x1011, 12)
    clip('00011', 0x1012, 12)
    ['00:12:00.000', '00:04:00.000'].each do |duration|
      worker = job
      worker.define_singleton_method(:execute) do |argv, _, **|
        if argv.first == 'encode'
          File.write(argv.last, 'incomplete')
        elsif argv.last.end_with?('m2ts')
          JSON.generate(streams: [{ codec_name: 'h264', id: '0x1011', width: 1920, height: 1080 },
                                  { codec_name: 'hdmv_pgs_subtitle', id: '0x1200', index: 1, codec_type: 'subtitle' }])
        else
          video = { codec_name: 'hevc', width: 3840, height: 1080, tags: { stereo_mode: 'left_right', DURATION: duration } }
          JSON.generate(streams: [video], format: { duration: '720' })
        end
      end
      error = assert_raises(Problem) { worker.run }
      assert_includes error.message, duration.start_with?('00:12') ? 'PGS' : 'duration'
      refute File.exist?(File.join(@root, 'Feature'))
    end
  end

  def test_both_input_limits_are_enforced_before_encoding
    plan = @index.plan
    assert plan.swap
    assert_equal [24, 1], plan.fps
    assert_in_delta 599, plan.seconds, 0.006
    assert_equal [7 * 192, 5 * 192], plan.pairs.first.map(&:bytes)
    task = job
    commands = []
    task.define_singleton_method(:execute) do |argv, dir, **|
      streams = [{ index: 1, id: '0x1100', codec_type: 'audio', codec_name: 'ac3' },
                 { index: 2, id: '0x1101', codec_type: 'audio', codec_name: 'truehd' },
                 { index: 3, id: '0x1200', codec_type: 'subtitle', codec_name: 'hdmv_pgs_subtitle' }]
      commands << argv
      case argv.first
      when 'probe'
        if argv.last.end_with?('.m2ts')
          raise 'Read past cut' unless File.size(File.join(dir, argv.last)) == 7 * 192
          JSON.generate(streams: [{ codec_name: 'h264', id: '0x1011', width: 1920, height: 1080 }, *streams])
        elsif argv.include?('-read_intervals')
          "0,0.000\n1,0.000\n2,0.020\n"
        else
          video = { codec_name: 'hevc', width: 3840, height: 1080,
                    tags: { stereo_mode: 'left_right', DURATION: '00:09:58.950' } }
          JSON.generate(streams: [video, *streams], format: { duration: '598.95' })
        end
      when 'encode'
        raise 'Wrong script' unless argv.include?('stereo.avs')
        raise 'Wrong eye order' unless File.read(File.join(dir, 'stereo.avs')).include?('swaplr=true')
        raise 'Base length' unless File.binread(File.join(dir, '0.264')) == 'v' * (175 * 7)
        raise 'Dependent length' unless File.binread(File.join(dir, '0.mvc')) == 'v' * (175 * 5)
        File.write(argv.last, 'preview')
      else raise 'Unexpected external command'
      end
    end
    result = task.run
    assert_equal 'completed', result[:state]
    assert_equal File.join(@root, 'Feature.TEST.3D.SBS.mkv'), result[:path]
    assert_equal %w[probe encode probe probe], commands.map(&:first)
    assert_equal '600', commands[1][commands[1].index('-t') + 1]
    assert_equal %w[0:v:0 1:1 1:2 3:3], commands[1].each_cons(2).filter_map { |key, arg| arg if key == '-map' }
    assert_equal 'copy', commands[1][commands[1].index('-c:a') + 1]
    refute_includes commands[1], 'aac'
    assert_includes commands[1], 'libx265'
    assert_equal '20', commands[1][commands[1].index('-crf') + 1]
    refute_includes commands.flatten.join(' '), @bd
    assert_raises(Conflict) { job.run }
    File.rename(result[:path], File.join(@root, 'Original.TEST.mkv'))
    @disc.merge!(folder: @root, letter: 'Folder1', batch_id: 'folder')
    task.instance_variable_set(:@final_name, -> { 'New title.TEST.3D.SBS.mkv' })
    assert_equal File.join(@root, 'New title.TEST.3D.SBS.mkv'), task.run[:path]
    assert_equal 'preview', File.read(File.join(@root, 'New title.TEST.3D.SBS.mkv'))
  end

  def test_custom_clip_limits_both_eyes_chapters_and_ffmpeg_and_refuses_overrun
    @cfg['bd3d_test_minutes'] = 2
    clip('00010', 0x1011, 3, 119)
    clip('00011', 0x1012, 2, 119)
    path = File.join(@bd, 'PLAYLIST', '00001.mpls')
    data = File.binread(path)
    data[12, 4] = [256].pack('N')
    data << [44, 3].pack('Nn')
    [0, 60, 120].each { |s| data << [1, 0, START + s * BlurayIndex::CLOCK, 0xffff, 0].pack('nnNnN') }
    File.binwrite(path, data)
    plan = @index.plan(2)
    assert_equal [0, 60 * BlurayIndex::CLOCK], plan.chapters
    assert_in_delta 119, plan.seconds, 0.006
    assert_equal [3 * 192, 2 * 192], plan.pairs.first.map(&:bytes)
    worker = job
    worker.define_singleton_method(:execute) do |argv, dir, **|
      if argv.first == 'encode'
        raise 'No test limit' unless argv[argv.index('-t') + 1] == '120'
        raise 'Read past limit' unless File.size(File.join(dir, '0.m2ts')) == 3 * 192
        File.write(argv.last, 'too long')
      elsif argv.last.end_with?('m2ts')
        JSON.generate(streams: [{ codec_name: 'h264', id: '0x1011', width: 1920, height: 1080 }])
      else
        JSON.generate(streams: [], format: { duration: '120.001' })
      end
    end
    assert_includes assert_raises(Problem) { worker.run }.message, 'exceeds'
    assert_empty Dir.glob(File.join(@root, '*.{iso,mkv,partial}'))
    assert_raises(BlurayIndex::Invalid) { @index.plan(13) }
  end

  def test_rejects_bad_or_incompatible_time_indexes
    clip('00011', 0x1012, 5, 550)
    assert_raises(BlurayIndex::Invalid) { job.run }
    clip('00011', 0x1012, 5, 598)
    assert_raises(BlurayIndex::Invalid) { job.run }
    File.binwrite(File.join(@bd, 'CLIPINF', '00011.clpi'), 'broken')
    assert_raises(BlurayIndex::Invalid) { job.run }
    assert_empty Dir.glob(File.join(@root, '*.{iso,mkv,partial}'))
  end

  def test_no_full_job_on_invalid_stream_or_cancel
    path = File.join(@bd, 'STREAM', '00010.m2ts')
    File.open(path, 'r+b') { |io| io.write("\0" * 192) }
    assert_match(/M2TS/, assert_raises(Problem) { job.run }.message)
    assert_raises(Cancelled) { BlurayIndex.new(@root, -> { true }).plan }
    assert_empty Dir.glob(File.join(@root, '*.{iso,mkv,partial}'))
  end
end
