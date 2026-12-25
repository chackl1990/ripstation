# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require 'stringio'
require_relative '../app/rip'
require_relative 'video_disc_fixture'

class Video2DTest < Minitest::Test
  include RipStation

  def setup
    @root = Dir.mktmpdir('2D video ')
    @disc = { root: @root, folder: @root, kind: 'bluray_video', label: 'Feature', letter: 'Folder1' }
    @tools = { ffmpeg: ENV.fetch('FFMPEG', 'ffmpeg'), ffprobe: ENV.fetch('FFPROBE', 'ffprobe') }
    @cfg = DEFAULTS.merge('video_formats' => { 'bluray_video' => 'ffmpeg_copy' }, 'min_minutes' => 0,
                          'paths' => { 'bluray_video_mkv' => @root })
  end

  def teardown
    FileUtils.remove_entry(@root)
  end

  def test_input_diagnostics_distinguish_access_read_and_write_errors
    worker = Task.new(@tools, @disc, @cfg, -> { false }, ->(_) {}) { |_| }
    assert_equal 'Source access (content protection)', worker.video_error_stage('Unable decrypt unit (AACS)!', 'Probe')
    assert_equal 'Disc read error', worker.video_error_stage('MEDIUM ERROR', 'Probe')
    assert_equal 'Destination write', worker.video_error_stage('No space left on device', 'Muxing')
    assert_equal 'Playlist identification', worker.video_error_stage('Invalid data', 'Playlist identification')
  end

  def timing_scan
    VideoVerification.new('streams' => [
      { 'index' => 0, 'codec_type' => 'video', 'avg_frame_rate' => '25/1' },
      { 'index' => 1, 'codec_type' => 'audio' }
    ])
  end

  def test_timing_reorders_b_frames_and_ignores_rounding
    scan = timing_scan
    [0, 0.08, 0.04, 0.12].each { |pts| scan.feed("0|#{pts}|0.04") }
    5.times { |i| scan.feed("1|#{0.032 * i}|0.032") }
    assert_includes scan.render.join, 'Change +0.0 ms'
    refute scan.warning
  end

  def test_timing_flags_a_gap_even_when_both_tracks_end_together
    scan = timing_scan
    scan.feed('0|0|0.160')
    scan.feed('1|0|0.032')
    scan.feed('1|0.128|0.032')
    text = scan.render.join
    assert scan.warning
    assert_includes text, 'Change +0.0 ms'
    assert_match(/Gap +[+]96.0 ms/, text)
    assert_includes text, 'Long frame'
  end

  def test_timing_reports_overlap_missing_pts_and_end_drift
    scan = timing_scan
    scan.feed('0|0|0.04')
    %w[0 0 2.032 N/A].each { |pts| scan.feed("1|#{pts}|0.032") }
    text = scan.render.join
    assert scan.warning
    assert_match(/Overlap +-32.0 ms/, text)
    assert_includes text, '1 missing timestamps'
    assert_includes text, 'Change +2024.0 ms'
  end

  def test_real_copy_and_encode_with_multiple_tracks_and_chapters
    sample = File.join(@root, 'sample.m2ts')
    SparsePGS.build(@tools[:ffmpeg], sample, seconds: 3, size: '160x96')
    copy, encode = VideoDiscFixture.run(@tools, @root, sample)
    assert_equal 'Sample.TEST.mkv', File.basename(encode)
    assert_equal 'Sample_t00.mkv', File.basename(copy)
    assert File.size?(copy)
    assert File.size?(encode)
    assert_empty Dir.glob(File.join(@root, '*.partial'))
  end

  def test_resuming_a_short_read_preserves_all_tracks_and_timestamps
    VideoDiscFixture.check_resume(@tools, @root)
  end

  def test_declared_pes_length_triggers_recovery_even_with_continuous_counters
    data = ''.b
    16.times do |i|
      data << [i, 0x47, 0x51, 0x00, 0x10 | i].pack('NC4')
      data << "\x00\x00\x01\xbd".b << [178].pack('n') << ("\0" * 178)
    end
    bad = data.dup
    bad.setbyte(5 * 192 + 13, 179)
    window = PacketWindow.new(VideoReader::BLOCK, [0x1100]) do |_, _, _, _, &check|
      [check.call(data), 1]
    end
    output = StringIO.new(''.b)
    window.push(output, bad)
    window.finish(output)
    assert_equal data, output.string
    assert_equal [[6 * 192, 0x1100, 'PES length', nil, 1, true]], window.events
  end

  def test_targeted_transport_retry_and_speed_restoration
    assert VideoDiscFixture.check_packet_retry(@tools[:ffmpeg], @root)
  end

  def test_discard_corrupt_packets_and_keep_decodable_short_titles
    result = VideoDiscFixture.check_recovery(@tools, @root)
    assert_equal 'completed', result[:state]
    assert result[:stereo_warning]
    assert result[:video_incomplete]
    assert_includes result[:message], '2 saved with errors'
    assert_includes result[:message], '1 verified 2D title'
    assert_match(/First error in stream 0 at 00:00:0[89]\./, result[:message])
    assert_match(/Reached 00:00:14\.0\d\d of 00:00:14\.000/, result[:message])
    assert_includes result[:message], 'Saved as .incomplete.mkv'
    Output.name_titles(result[:path], 'Renamed', previous: 'Sample')
    assert File.size?(File.join(result[:path], 'Renamed_t01.incomplete.mkv'))
    assert_empty Dir.glob(File.join(@root, '*.partial'))
  end

  def test_first_corrupt_packet_location_survives_split_lines_reorder_and_progress
    log = JobLog.new
    log.feed("out_time_us=62000000\n[in#0/mpegts @ 0x1234] [warning] Packet corr")
    log.feed("upt (stream = 0, dts = 383321250), dropping it.\r\n")
    log.feed("out_time_us=70000000\n[warning] Packet corrupt (stream = 1, dts = NOPTS).\n")
    errors = log.input_errors
    log.start_encode
    assert_equal({ count: 0 }, log.input_errors)
    task = uhd_task
    plan = DiscTitles::Plan.new('00003.mpls', [['00000']], 3360.41667)
    layout = FFmpegVideo::VideoLayout.new({ 'index' => 0, 'start_time' => '4197', 'time_base' => '1/90000' }, [], [])
    task.packet_report(plan, layout, nil, errors)
    lines = task.instance_variable_get(:@packet_report)
    assert_equal 2, lines.size
    assert_includes lines.first, '00:01:02.125 · stream 0'
    assert_includes lines.last, '~00:01:10.000 · stream 1'
    issue = task.video_issue(plan, layout, errors, 3360.41667, false)
    assert_includes issue.message, '2 corrupt packets · First error in stream 0 at 00:01:02.125'
    assert_includes issue.message, 'Reached 00:56:00.417 of 00:56:00.417 (100.0%)'
    plan.items << ['00001']
    assert_includes task.video_issue(plan, layout, errors, 90, true).message, 'at ~00:01:02.000'
  end

  def test_nonzero_input_failure_can_keep_a_playable_part_but_write_failure_cannot
    stream = File.join(@root, 'BDMV', 'STREAM', '00000.m2ts')
    FileUtils.mkdir_p(File.dirname(stream))
    SparsePGS.build(@tools[:ffmpeg], stream, seconds: 3, size: '160x96')
    [false, true].each do |write_failure|
      task = Task.new(@tools, @disc, @cfg, -> { false }, ->(_) {}) { |_| }
      video = task.video_info(@root, ['-i', stream]).fetch('streams').first
      start = (Float(video.fetch('start_time')) * BlurayIndex::CLOCK).round
      VideoDiscFixture.playlist(@root, 3, ['00000'], start: start, seconds: 12, languages: SparsePGS::LANGUAGES)
      task.define_singleton_method(:write_video) do |*args|
        super(*args)
        @job_log.feed("[in#0/mpegts @ 0abc] [fatal] corrupt input packet in stream 0\n")
        @job_log.feed("[out#0/matroska @ 0def] [error] Error writing trailer\n") if write_failure
        raise EncoderError, 'FFmpeg failed'
      end
      if write_failure
        error = assert_raises(EncoderError) { task.run }
        assert_includes error.message, 'Last FFmpeg progress'
        assert_empty Dir.glob(File.join(@root, '*.partial'))
        assert_equal 1, Dir.glob(File.join(@root, '**', '*.mkv')).size
      else
        result = task.run
        assert result[:video_errors]
        assert_in_delta 25, result[:percent], 1
        assert_equal ['Feature_t00.incomplete.mkv'].push(VideoVerification::FILE).sort, Dir.children(result[:path]).sort
        assert_includes result[:message], 'Input error'
      end
    end
  end

  def test_native_libbluray_movie_menu_and_short_clips
    skip 'Install bd_list_titles for native review' unless Gem.win_platform? || ENV['CI'] ||
      ENV.fetch('PATH').split(File::PATH_SEPARATOR).any? { |path| File.executable?(File.join(path, 'bd_list_titles')) }
    assert VideoDiscFixture.check_playlist_review
  end

  def test_libbluray_index_is_not_a_playlist_number
    output = "Main title: 2\r\nindex: 1 duration: 00:20:00 (playlist: 00002.mpls)\r\n" \
             "index: 2 duration: 01:00:00 (playlist: 00000.mpls)\r\n"
    names, main = PlaylistReview.parse(output)
    assert_equal '00000.mpls', main
    assert_includes names, '00002.mpls'
    assert_raises(Problem) { PlaylistReview.parse(output.sub('title: 2', 'title: 9')) }
    assert_raises(Problem) { PlaylistReview.parse('') }
  end

  def test_review_never_drops_an_episode_or_reinstates_a_loop
    [0, 1, 2].each { |i| VideoDiscFixture.playlist(@root, i, [format('%05d', [i, 1].min)], start: 0, seconds: 1200) }
    VideoDiscFixture.playlist(@root, 3, ['00003'] * 8, start: 0, seconds: 120)
    review = PlaylistReview.new(-> { false }, ->(_) {})
    def review.scan = "Main title: 1\nindex: 1 (playlist: 00003.mpls)\nindex: 2 (playlist: 00000.mpls)\n"
    excluded = []
    plans = DiscTitles.new(@disc, -> { false }, review: review).plans(10, excluded) { |_| }
    titles = StereoTitles.new(plans, excluded, timing: :copy_2d, review: review)
    rows = titles.snapshot
    assert_equal %w[pending pending duplicate loop], rows.map { |r| r[:state] }
    assert_equal [nil, true, nil, true], rows.map { |r| r[:review] }
    assert_equal 2400, titles.remaining[:seconds]
    assert rows[1][:selected]
    assert_raises(Problem) { titles.select('00003.mpls', true) }
    assert_equal 1, excluded.size
  end

  def test_review_failure_is_advisory_but_cancel_propagates
    messages = []
    cancelled = false
    review = PlaylistReview.new(-> { cancelled }, messages.method(:<<), tool: File.join(@root, 'absent'))
    review.capture('00000.mpls', 'MPLS')
    review.annotate({}, [])
    assert_match(/review unavailable/, messages.last)
    review.capture('00000.mpls', 'MPLS')
    cancelled = true
    assert_raises(Cancelled) { review.annotate({}, []) }
  end

  def test_unique_titles_loop_detection_and_multiple_segments
    [%w[00001 00002], %w[00001 00002], %w[00001 00003], %w[00001 00002] * 3, ['00090']].each_with_index do |ids, i|
      VideoDiscFixture.playlist(@root, i, ids, start: 45_000, seconds: 100)
    end
    excluded = []
    plans = DiscTitles.new(@disc, -> { false }).plans(3, excluded) { |_| }
    assert_equal %w[00000.mpls 00002.mpls], plans.map(&:title)
    assert_equal [200, 200], plans.map(&:seconds)
    assert_equal ['-playlist', '2', '-i', "bluray:#{@root}"], plans.last.input
    assert_equal 3, excluded.one? && excluded.first[:repetitions]
  end

  def test_menu_with_a_distinct_first_clip_reports_one_pass_and_skips_all_47_segments
    menu = ['00100'] + ['00101'] * 46
    VideoDiscFixture.playlist(@root, 100, menu, start: 189_000_000, seconds: 126 + 5.0 / 24)
    VideoDiscFixture.playlist(@root, 1, menu, start: 189_000_000, seconds: 127, chapters: [0, 100])
    VideoDiscFixture.playlist(@root, 2, menu + ['00102'], start: 0, seconds: 127)
    VideoDiscFixture.playlist(@root, 3, %w[00300 00000], start: 0, seconds: 1200)
    excluded = []
    messages = []
    plans = DiscTitles.new(@disc, -> { false }).plans(10, excluded) { |s| messages << s }
    assert_equal %w[00001.mpls 00002.mpls 00003.mpls], plans.map(&:title)
    assert_equal 1, excluded.size
    assert_equal ['00100.mpls', 'loop', 47, 46], excluded.first.values_at(:name, :state, :segments, :repetitions)
    assert_in_delta 126.20833, excluded.first[:seconds], 0.0001
    assert_includes messages.first, '00100.m2ts once, then 00101.m2ts 46 times'
  end

  def test_longer_opening_animation_followed_by_seventy_short_repeats
    pass = ['00003'] * 70
    menu = ['00002'] + pass
    opts = { start: 27_000_000, seconds: 60.04, overrides: { '00002' => { seconds: 75.04 } } }
    VideoDiscFixture.playlist(@root, 0, ['00000'], start: 27_000_000, seconds: 7681.44,
                              chapters: Array.new(24) { |i| i * 300 })
    VideoDiscFixture.playlist(@root, 1, ['00005'], start: 27_000_000, seconds: 4.96)
    VideoDiscFixture.playlist(@root, 2, menu, **opts)
    VideoDiscFixture.playlist(@root, 3, pass, **opts)
    VideoDiscFixture.playlist(@root, 4, menu, **opts, chapters: [0, 60])
    VideoDiscFixture.playlist(@root, 5, menu + ['00004'], **opts)
    VideoDiscFixture.playlist(@root, 6, menu, **opts, overrides: { '00002' => { seconds: 1800 } })
    VideoDiscFixture.playlist(@root, 7, menu.take(10), **opts)
    VideoDiscFixture.playlist(@root, 8, menu, **opts, overrides: { '00002' => { start: 26_999_999, seconds: 75.04 } })
    excluded = []
    plans = DiscTitles.new(@disc.merge(kind: 'bluray_uhd'), -> { false }).plans(10, excluded) { |_| }
    assert_equal %w[00000.mpls 00004.mpls 00005.mpls 00006.mpls 00007.mpls 00008.mpls], plans.map(&:title)
    assert_in_delta 7681.44, plans.first.seconds, 0.001
    assert_equal 24, plans.first.chapters.size
    assert_equal %w[00002.mpls 00003.mpls], excluded.map { |t| t[:name] }
    assert_equal [71, 70, 60.04], excluded.first.values_at(:segments, :repetitions, :seconds)
    assert_includes excluded.first[:description], '00002.m2ts once, then 00003.m2ts 70 times'
  end

  def test_unreadable_feature_and_loop_do_not_publish_a_menu
    VideoDiscFixture.playlist(@root, 0, ['00000'], start: 0, seconds: 7200)
    VideoDiscFixture.playlist(@root, 2, ['00002'] + ['00003'] * 70, start: 27_000_000, seconds: 60.04,
                              overrides: { '00002' => { seconds: 75.04 } })
    worker = Task.new(@tools, @disc, @cfg, -> { false }, ->(_) {}) { |_| }
    attempted = []
    worker.define_singleton_method(:save_2d_title) do |plan, _file, _report|
      attempted << plan.title
      raise Problem, 'Cannot open source'
    end
    error = assert_raises(EncoderError) { worker.run }
    assert_includes error.message, '00000.mpls · Cannot open source'
    assert_equal ['00000.mpls'], attempted
    assert_empty Dir.glob(File.join(@root, '**', '*.mkv'))
  end

  def test_short_lead_in_before_menu_and_eleven_minute_feature
    VideoDiscFixture.playlist(@root, 2, %w[00003 00001], start: 188_865_000, seconds: 4.004,
                              overrides: { '00001' => { start: 188_793_000, seconds: 657.0730667 } })
    menu = %w[00008 00100] + ['00101'] * 46
    lead = { '00008' => { seconds: 3 } }
    options = { start: 189_000_000, seconds: 35.25, overrides: lead }
    VideoDiscFixture.playlist(@root, 100, menu, **options)
    VideoDiscFixture.playlist(@root, 101, menu + ['00102'], **options)
    VideoDiscFixture.playlist(@root, 102, menu, **options, chapters: [0, 1])
    VideoDiscFixture.playlist(@root, 103, menu, **options, overrides: lead.merge('00100' => { start: 188_999_999 }))
    VideoDiscFixture.playlist(@root, 104, menu, **options, overrides: { '00008' => { seconds: 600 } })
    excluded = []
    plans = DiscTitles.new(@disc, -> { false }).plans(DEFAULTS.fetch('min_minutes'), excluded) { |_| }
    assert_equal %w[00002.mpls 00101.mpls 00102.mpls 00103.mpls 00104.mpls], plans.map(&:title)
    assert_in_delta 661.077067, plans.first.seconds, 0.00001
    assert_equal 1, excluded.size
    assert_equal ['00100.mpls', 'loop', 48, 46, 35.25], excluded.first.values_at(:name, :state, :segments, :repetitions, :seconds)
  end

  def test_compatible_track_subsets_and_conflicting_pid_definitions
    clips = %w[00003 00001 00004]
    tracks = { 0x1100 => 'eng', 0x1200 => 'deu' }
    options = { start: 45_000, seconds: 300, languages: tracks }
    VideoDiscFixture.playlist(@root, 0, clips, **options, overrides: {
      '00003' => { languages: { 0x1100 => 'und' } }, '00004' => { languages: { 0x1100 => 'und', 0x1201 => 'ita' } }
    })
    VideoDiscFixture.playlist(@root, 1, clips, **options, overrides: { '00001' => { languages: { 0x1100 => 'fra' } } })
    VideoDiscFixture.playlist(@root, 2, clips, **options, overrides: { '00004' => { audio_codec: 0x80 } })
    excluded = []
    plans = DiscTitles.new(@disc, -> { false }).plans(10, excluded) { |_| }
    assert_equal ['00000.mpls'], plans.map(&:title)
    assert_equal tracks.merge(0x1201 => 'ita'), plans.first.languages
    assert_equal %w[00001.mpls 00002.mpls], excluded.map { |row| row[:name] }
    assert_match(/0x1100 in 00001.m2ts/, excluded[0][:error])
    assert_match(/0x1100 in 00004.m2ts/, excluded[1][:error])
  end

  def test_minimum_length_precedes_track_checks_and_only_full_titles_are_attempted
    audio = { 0x1100 => 'deu' }
    VideoDiscFixture.playlist(@root, 0, %w[00001 00004], start: 0, seconds: 8.04136,
                              overrides: { '00004' => { seconds: 12.11209, languages: audio } })
    VideoDiscFixture.playlist(@root, 1, ['00003'] * 8, start: 0, seconds: 217.41667)
    VideoDiscFixture.playlist(@root, 3, ['00000'], start: 0, seconds: 3360.41667,
                              languages: (0x1100..0x1103).to_h { |pid| [pid, 'eng'] })
    # A conflict really would fail the title if it met the minimum.
    VideoDiscFixture.playlist(@root, 4, %w[00005 00006], start: 0, seconds: 299.99, languages: audio,
                              overrides: { '00006' => { languages: { 0x1100 => 'ita' } } })
    VideoDiscFixture.playlist(@root, 5, %w[00007 00008], start: 0, seconds: 300)
    excluded = []
    plans = DiscTitles.new(@disc, -> { false }).plans(10, excluded) { |_| }
    assert_equal %w[00003.mpls 00005.mpls], plans.map(&:title)
    assert_equal 4, plans.first.languages.size
    assert_equal 1, excluded.size
    assert_equal ['00001.mpls', 'loop', 8], excluded.first.values_at(:name, :state, :repetitions)
  end

  def test_late_tracks_are_rescanned_and_required
    task = uhd_task
    plan = DiscTitles::Plan.new('00002.mpls', [], 661, [], { 0x1100 => 'eng', 0x1200 => 'deu' },
                               %w[-playlist 2 -i bluray:disc])
    video = { 'codec_type' => 'video', 'id' => '0x1011', 'codec_name' => 'hevc', 'width' => 1920, 'index' => 0 }
    audio = { 'codec_type' => 'audio', 'id' => '0x1100', 'codec_name' => 'pcm_bluray', 'index' => 1 }
    pgs = { 'codec_type' => 'subtitle', 'id' => '0x1200', 'codec_name' => 'hdmv_pgs_subtitle', 'index' => 2 }
    inputs = []
    task.define_singleton_method(:video_info) do |_, input|
      inputs << input
      { 'streams' => inputs.size == 2 ? [video, audio, pgs] : [video, audio] }
    end
    retry_plan = plan.dup
    layout = task.probe_video_layout(@root, plan)
    assert_equal [audio, pgs], layout.tracks
    assert_equal [%w[-playlist 2 -i bluray:disc], plan.input], inputs
    args = task.video_command(plan, 'out.mkv', layout, 661, nil, nil, nil)
    assert_equal plan.input, args[args.index('-analyzeduration'), plan.input.size]
    refute_includes args, '-max_interleave_delta'
    error = assert_raises(Problem) { task.probe_video_layout(@root, retry_plan) }
    assert_match(/0x1200 \(deu\)/, error.message)
  end

  def test_four_audio_streams_use_a_finite_interleave_window
    task = uhd_task
    plan = DiscTitles::Plan.new('00003.mpls', [], 3360, [], {}, %w[-playlist 3 -i bluray:disc])
    video = { 'codec_type' => 'video', 'id' => '0x1011', 'codec_name' => 'h264', 'width' => 1920, 'index' => 0 }
    tracks = %w[pcm_bluray dts truehd pcm_bluray].map.with_index do |codec, i|
      { 'codec_type' => 'audio', 'codec_name' => codec, 'index' => i + 1, 'id' => format('0x%x', 0x1100 + i) }
    end
    layout = task.video_streams(plan, [video, *tracks])
    args = task.video_command(plan, 'out.mkv', layout, 3360, nil, nil, nil)
    assert_equal '120000000', args.fetch(args.index('-max_interleave_delta') + 1)
    assert_equal %w[0:0 0:1 0:2 0:3 0:4], args.each_cons(2).filter_map { |k, v| v if k == '-map' }
    assert_equal 'copy', args.fetch(args.index('-c:v') + 1)
    assert_equal 2, args.count('pcm_s16le')
  end

  def test_timestamp_jump_reorders_the_staged_mkv_once_and_rechecks_it
    stream = File.join(@root, 'BDMV', 'STREAM', '00000.m2ts')
    FileUtils.mkdir_p(File.dirname(stream))
    SparsePGS.build(@tools[:ffmpeg], stream, seconds: 3, size: '160x96')
    log = JobLog.new(@root, "Y-#{'f' * 24}")
    messages = []
    warning = "[matroska] [warning] Starting new cluster due to backward timestamp jump in stream 2: delta -89090 ms\n"
    original = File.join(@root, 'before.mkv')
    build = lambda do
      job = Task.new(@tools, @disc, @cfg, -> { false }, ->(msg) { messages << msg }, job_log: log) { |_| }
      job.define_singleton_method(:write_video) do |*args|
        super(*args)
        FileUtils.copy_file(args[1].last, original)
        log.feed(warning)
      end
      job
    end
    worker = build.call
    video = worker.video_info(@root, ['-i', stream]).fetch('streams').first
    start = (Float(video.fetch('start_time')) * BlurayIndex::CLOCK).round
    VideoDiscFixture.playlist(@root, 3, ['00000'], start: start, seconds: 3, chapters: [0, 2], languages: SparsePGS::LANGUAGES)
    file = File.join(worker.run[:path], 'Feature_t00.mkv')
    assert_equal 1, messages.grep(/Reordering packets/).size
    refute log.timestamp_jump
    hashes = [original, file].map { |path| VideoDiscFixture.stream_hashes(@tools[:ffmpeg], path) }
    assert_equal hashes.first, hashes.last
    assert_equal 2, worker.video_info(@root, ['-i', file])['chapters'].size
    assert_equal ['Feature_t00.mkv'].push(VideoVerification::FILE).sort, Dir.children(File.dirname(file)).sort

    messages.clear
    worker = build.call
    worker.define_singleton_method(:reorder_video) do |*args|
      super(*args)
      log.feed(warning)
    end
    failure = assert_raises(EncoderError) { worker.run }
    assert_includes failure.message, 'backward MKV timestamp jump'
    assert_equal 1, messages.grep(/Reordering packets/).size
    assert_equal [file], Dir.glob(File.join(@root, '**', '*_t00.mkv'))
    assert_empty Dir.glob(File.join(@root, '**', 'reorder-*'))
  end

  def test_2d_from_3d_copies_only_the_base_view_to_the_regular_folder
    stream = File.join(@root, 'BDMV', 'STREAM', '00000.m2ts')
    FileUtils.mkdir_p(File.dirname(stream))
    SparsePGS.build(@tools[:ffmpeg], stream, seconds: 3, size: '160x96')
    cfg = @cfg.merge('video_formats' => { 'bluray_3d' => 'ffmpeg_copy' }, 'video2d_test' => true)
    task = Task.new(@tools, @disc.merge(kind: 'bluray_3d'), cfg, -> { false }, ->(_) {}) { |_| }
    video = task.video_info(@root, ['-i', stream]).fetch('streams').first
    start = (Float(video.fetch('start_time')) * BlurayIndex::CLOCK).round
    VideoDiscFixture.playlist(@root, 0, ['00000'], start: start, seconds: 3, languages: SparsePGS::LANGUAGES)
    file = File.join(task.run[:path], 'Feature_t00.mkv')
    assert File.file?(file)
    assert_equal 'h264', task.video_info(@root, ['-i', file])['streams'].first['codec_name']
    plan = DiscTitles::Plan.new
    layer = video.merge('id' => '0x1012', 'codec_name' => 'hevc')
    assert_raises(Problem) { task.video_streams(plan, [video, layer]) }
  end

  def test_one_minute_test_limits_input_and_output_of_longest_title
    [300, 900].each_with_index do |length, i|
      VideoDiscFixture.playlist(@root, i, [format('%05d', i)], start: 0, seconds: length)
    end
    cfg = @cfg.merge('video_formats' => { 'bluray_video' => 'ffmpeg_encode' }, 'video2d_test' => true,
                     'video2d_test_minutes' => 1, 'min_minutes' => 60)
    task = Task.new(@tools, @disc, cfg, -> { false }, ->(_) {}) { |_| }
    task.define_singleton_method(:video_info) do |_, _input|
      { 'streams' => [{ 'index' => 0, 'codec_type' => 'video', 'codec_name' => 'h264', 'width' => 1920,
                        'height' => 1080, 'pix_fmt' => 'yuv420p', 'avg_frame_rate' => '24000/1001' }] }
    end
    calls = []
    task.define_singleton_method(:write_video) do |_dir, args, _duration, _report, source|
      raise if source
      calls << args
      raise Cancelled
    end
    assert_raises(Cancelled) { task.run }
    assert_equal 1, calls.size
    args = calls.first
    assert_equal '1', args[args.index('-playlist') + 1]
    assert_equal 2, args.count('-t')
    refute_includes args, '+discardcorrupt'
    assert_operator args.index('-t'), :<, args.index('-i')
    assert_operator args.rindex('-t'), :>, args.rindex('-i')
    assert args.each_cons(2).all? { |key, value| key != '-t' || value.to_f.between?(59, 60) }
    assert_empty Dir.glob(File.join(@root, '*.partial'))
  end

  def test_dvd_title_numbers_and_cell_times
    folder = File.join(@root, 'VIDEO_TS')
    Dir.mkdir(folder)
    vmg = 'DVDVIDEO-VMG'.b.ljust(4096, "\0")
    vmg[196, 4] = [1].pack('N')
    vmg[2048, 2] = [2].pack('n')
    vmg[2056, 24] = [0, 1, 2, 0, 1, 1, 100].pack('CCnnCCN') * 2
    File.binwrite(File.join(folder, 'VIDEO_TS.IFO'), vmg)
    vts = 'DVDVIDEO-VTS'.b.ljust(6144, "\0")
    vts[200, 8] = [1, 2].pack('N2')
    vts[2048, 20] = [1, 0, 19, 12, 1, 1, 1, 2].pack('nnNNn4')
    vts[4096, 2] = [1].pack('n')
    vts[4108, 4] = [16].pack('N')
    vts[4114, 2] = [2, 2].pack('CC')
    vts[4342, 4] = [236, 238].pack('n2')
    vts[4348, 2] = [1, 2].pack('CC')
    2.times { |i| vts[4350 + i * 24, 24] = [0, 0x00013040, i * 120, 0, 0, i * 120 + 119].pack('N6') }
    File.binwrite(File.join(folder, 'VTS_01_0.IFO'), vts)
    plans = DiscTitles.new(@disc.merge(kind: 'dvd_video'), -> { false }).plans(2, []) { |_| }
    assert_equal ['DVD title 01'], plans.map(&:title)
    assert_equal [0, 90], plans.first.chapters
    assert_equal 180, plans.first.seconds
    assert_equal ['-f', 'dvdvideo', '-title', '1', '-i', @root], plans.first.input
  end

  def test_selection_recovery_and_incomplete_file_cleanup
    4.times { |i| VideoDiscFixture.playlist(@root, i, [format('%05d', i)], start: 0, seconds: 75) }
    task = Task.new(@tools, @disc, @cfg, -> { false }, ->(_) {}) do |values|
      values[:stereo_titles]&.select('00002.mpls', false)
    end
    task.define_singleton_method(:save_2d_title) do |plan, file, report|
      report.call('Copying 2D', 0, 0, timing: { kind: :copy_2d, total: plan.seconds }, position: 0)
      with_title_file(file) do
        File.write(file, plan.title)
        raise Problem, 'Broken title' if plan.title == '00001.mpls'
      end
    end
    result = task.run
    assert result[:stereo_warning]
    assert_equal %w[Feature_t00.mkv Feature_t03.mkv].push(VideoVerification::FILE).sort, Dir.children(result[:path]).sort
    assert_includes result[:message], '1 deselected'
    assert_includes result[:message], '1 failed'
    assert_includes result[:message], 'First failure · 00001.mpls · Broken title'
  end

  def test_skip_stops_live_ffmpeg_and_preserves_title_numbers
    3.times { |i| VideoDiscFixture.playlist(@root, i, [format('%05d', i)], start: 0, seconds: 75) }
    @cfg['keep_partial'] = true
    titles = nil
    messages = []
    task = Task.new(@tools, @disc, @cfg, -> { false }, ->(msg) { messages << msg }) do |data|
      titles ||= data[:stereo_titles]
    end
    task.define_singleton_method(:save_2d_title) do |plan, file, report|
      with_title_file(file) do
        if plan.title == '00001.mpls'
          args = [@tools[:ffmpeg], '-nostdin', '-v', 'error', '-re', '-f', 'lavfi', '-i', 'color=size=64x64:rate=24',
                  '-t', '12', '-c:v', 'libx264', '-f', 'matroska', file]
          execute(args, File.dirname(file), quiet: true) do
            titles.skip(plan.title) if File.exist?(file)
            File.size?(file)
          end
          raise 'FFmpeg should have been stopped'
        end
        File.write(file, plan.title)
      end
    end
    result = task.run
    # These synthetic titles contain the playlist name instead of MKV bytes.
    assert result[:stereo_warning]
    assert_includes result[:video_report], 'Timing check unavailable'
    assert_equal 'completed', result[:state]
    assert_includes result[:message], '1 skipped while running'
    assert_equal %w[completed skipped completed], titles.snapshot.map { |t| t[:state] }
    assert_equal %w[Feature_t00.mkv Feature_t02.mkv].push(VideoVerification::FILE).sort, Dir.children(result[:path]).sort
    assert_equal 1, messages.grep(/Skipped 00001.mpls/).size
    assert_empty Dir.glob(File.join(@root, '*.partial'))
  end

  def test_skipping_only_title_leaves_no_folder
    VideoDiscFixture.playlist(@root, 0, ['00000'], start: 0, seconds: 75)
    titles = nil
    task = Task.new(@tools, @disc, @cfg, -> { false }, ->(_) {}) { |data| titles ||= data[:stereo_titles] }
    task.define_singleton_method(:save_2d_title) do |plan, file, _|
      with_title_file(file) do
        File.write(file, 'partial')
        titles.skip(plan.title)
        check!
      end
    end
    result = task.run
    assert_equal 'skipped', result[:state]
    assert_equal 0, result[:bytes]
    assert_nil result[:path]
    assert_equal ['BDMV'], Dir.children(@root)
  end

  def test_2d_profiles_keep_their_own_codec_quality_and_memory_limit
    settings = Settings.new(@root)
    Video2D::TYPES.each do |kind|
      { 'ffmpeg_encode' => 'max_encode_jobs', 'ffmpeg_copy' => 'max_copy_jobs' }.each do |mode, pool|
        cfg = settings.validate('video_formats' => { kind => mode }, 'video2d_test' => true,
                                'video2d_encoder' => 'qsv', 'video2d_codec' => 'h265', 'video2d_quality' => 'custom',
                                'video2d_icq' => 16, 'video2d_memory_gb' => 12)
        disc = { kind: kind }
        assert Targets.mkv?(cfg, disc)
        assert_equal pool, Targets.pool(cfg, disc)
        assert_equal mode == 'ffmpeg_encode', Targets.preview?(cfg, disc)
        assert_equal kind == 'bluray_3d', Targets.base_view?(cfg, disc)
        assert_equal ['cpu', 'h264', 8], cfg.values_at('bd3d_encoder', 'bd3d_codec', 'bd3d_memory_gb')
        assert_equal 16, BD3D.level(Video2D.encoder(cfg))
      end
    end
    assert_raises(Problem) { settings.validate('video_formats' => { 'dvd_video' => 'mkvmerge' }) }
    Video2D::DIRECT_TYPES.each do |kind|
      cfg = settings.validate('video_formats' => { kind => 'mkvmerge' })
      assert_equal 'max_copy_jobs', Targets.pool(cfg, { kind: kind })
    end
    assert_raises(Problem) { settings.validate('video2d_encoder' => 'other') }
    assert_raises(Problem) { settings.validate('video_formats' => { 'vcd' => 'ffmpeg_encode' }) }
    assert_raises(Problem) { settings.validate('video2d_test_minutes' => 0) }
  end

  def test_hdr_requires_a_safe_profile_and_verified_output
    hdr = { 'pix_fmt' => 'yuv420p10le', 'codec_name' => 'hevc', 'color_primaries' => 'bt2020',
            'color_transfer' => 'smpte2084', 'color_space' => 'bt2020nc' }
    colors = VideoColor.new(hdr)
    cfg = Video2D.encoder(DEFAULTS)
    assert_raises(EncoderError) { colors.encode_args(cfg, [24, 1]) }
    cfg['bd3d_codec'] = 'h265'
    BD3D::ENCODERS.each_key do |engine|
      args = colors.encode_args(cfg.merge('bd3d_encoder' => engine), [24, 1])
      assert_includes args, engine == 'cpu' ? 'yuv420p10le' : 'p010le'
      assert_includes args, 'smpte2084'
    end
    assert_raises(EncoderError) { colors.verify!(hdr.merge('pix_fmt' => 'yuv420p')) }
    assert_raises(EncoderError) { colors.verify!(hdr.merge('color_transfer' => 'bt709')) }
    colors.read_frames('frames' => [{ 'side_data_list' => [{ 'side_data_type' => 'DOVI configuration record' }] }])
    assert_raises(EncoderError) { colors.encode_args(cfg, [24, 1]) }
  end

  def test_lossless_uhd_keeps_picture_in_picture_without_requiring_mkvmerge
    stream = File.join(@root, 'BDMV', 'STREAM', '00000.m2ts')
    FileUtils.mkdir_p(File.dirname(stream))
    system(@tools[:ffmpeg], '-v', 'error', '-f', 'lavfi', '-i', 'color=size=160x96:rate=24',
           '-f', 'lavfi', '-i', 'color=size=320x192:rate=24', '-map', '0:v', '-map', '1:v',
           '-t', '2', '-c:v', 'libx264', '-preset', 'ultrafast', '-streamid', '0:6912', '-streamid', '1:4113',
           '-f', 'mpegts', '-mpegts_m2ts_mode', '0', stream, exception: true)
    task = uhd_task
    video = task.video_info(@root, ['-i', stream]).fetch('streams').last
    start = (Float(video.fetch('start_time')) * BlurayIndex::CLOCK).round
    VideoDiscFixture.playlist(@root, 0, ['00000'], start: start, seconds: 2)
    file = File.join(task.run[:path], 'Feature_t00.mkv')
    output = task.video_info(@root, ['-i', file]).fetch('streams')
    assert_equal [320, 160], output.map { |s| s['width'] }
    assert_equal [1, 0], output.map { |s| s.dig('disposition', 'default') }
  end

  def test_uhd_stream_layout_and_truehd_core_are_matched_by_pid
    task = uhd_task
    plan = DiscTitles::Plan.new('00001.mpls', [], 60, [], { 0x1100 => 'deu' })
    base = { 'id' => '0x1011', 'codec_type' => 'video', 'codec_name' => 'hevc', 'width' => 3840 }
    extra = base.merge('id' => '0x1015', 'width' => 1920)
    audio = { 'id' => '0x1100', 'codec_type' => 'audio', 'codec_name' => 'truehd', 'channels' => 8 }
    streams = [extra, audio, base, audio.merge('codec_name' => 'ac3', 'channels' => 0)]
    layout = task.video_streams(plan, streams)
    assert_equal base, layout.primary
    assert_equal extra, layout.layer
    identified = [{ 'id' => 2, 'type' => 'audio', 'properties' => { 'stream_id' => 0x1100, 'audio_channels' => 8 } },
                  { 'id' => 3, 'type' => 'audio', 'properties' => { 'stream_id' => 0x1100, 'audio_channels' => 6 } },
                  { 'id' => 0, 'type' => 'video', 'properties' => { 'stream_id' => 0x1011 } }]
    options = task.dolby_track_options(identified, layout)
    assert_includes options, '0:0,0:2,0:3'
    assert_equal [%w[audio truehd ger] + [8], %w[audio ac3 ger] + [6]], layout.expected
    assert_raises(Problem) { task.dolby_track_options(identified + [{ 'type' => 'video' }], layout) }
    assert_raises(Problem) { task.video_streams(plan, streams + [extra.merge('id' => '0x1016')]) }
    assert_raises(Problem) { task.video_streams(plan, [base, extra.merge('codec_type' => 'data'), audio]) }
    assert_raises(Problem) { task.video_streams(plan, [extra, audio]) }
    assert_raises(Problem) { uhd_task('ffmpeg_encode').video_streams(plan, streams) }
  end

  def test_mkvmerge_exit_zero_can_mean_unknown_input_or_an_incomplete_playlist
    plan = DiscTitles::Plan.new('00000.mpls', [%w[00300], %w[00000]])
    task = uhd_task
    @tools[:mkvmerge] = 'mkvmerge'
    messages = []
    task.instance_variable_set(:@log, ->(s) { messages << s })
    task.define_singleton_method(:execute) do |*args, **|
      '{"container":{"recognized":false,"supported":false},"warnings":[],"errors":[]}'
    end
    info = task.identify_dolby_input(@root, plan.title)
    refute task.dolby_playlist?(info, plan)
    assert_includes messages.first, 'recognized=false · supported=false'
    paths = ['Z:\BDMV\STREAM\00300.m2ts', 'Z:\BDMV\STREAM\00000.m2ts']
    info = { 'container' => { 'recognized' => true, 'supported' => true,
                              'properties' => { 'playlist' => true, 'playlist_file' => paths } } }
    assert task.dolby_playlist?(info, plan)
    paths.reverse!
    assert_raises(Problem) { task.dolby_playlist?(info, plan) }
    paths.pop
    assert_raises(Problem) { task.dolby_playlist?(info, plan) }
  end

  def test_dolby_copy_preserves_clip_boundaries_and_removes_work_files
    plan = VideoDiscFixture.check_staging(@tools, @root)
    @tools[:mkvmerge] = RbConfig.ruby # Identification and mux below are simulated.
    task = uhd_task
    source = File.join(@root, 'BDMV', 'PLAYLIST', plan.title)
    target = File.join(@root, 'title.mkv')
    paths = []
    task.define_singleton_method(:identify_dolby_input) do |_, path|
      paths << path
      next({ 'container' => { 'recognized' => false, 'supported' => false } }) if path == source
      { 'container' => { 'recognized' => true, 'supported' => true,
                         'properties' => { 'playlist' => true, 'playlist_file' => %w[00300.m2ts 00000.m2ts] } } }
    end
    task.define_singleton_method(:mux_dolby_playlist) { |*, **| raise Cancelled, 'Cancelled by operator' }
    run = -> { task.merge_dolby_vision(@root, plan, target, ->(*) {}, [], nil) }
    assert task.instance_variable_get(:@cfg)['uhd_stage_playlist']
    task.instance_variable_get(:@cfg)['uhd_stage_playlist'] = false
    assert_match(/disabled/, assert_raises(Problem, &run).message)
    assert_equal [source], paths
    task.instance_variable_get(:@cfg)['uhd_stage_playlist'] = true
    assert_raises(Cancelled, &run)
    refute_equal source, paths.last
    refute File.exist?(paths.last)
    assert File.exist?(source)
    File.truncate(plan.input.last, 6144)
    assert_match(/complete playlist segments/, assert_raises(Problem, &run).message)
    assert_empty Dir.glob(File.join(@root, 'DV-*'))
    refute File.exist?(target)
  end

  def test_dolby_verification_rejects_hdr10_missing_flags_and_late_packet_loss
    task = uhd_task
    config = { 'side_data_type' => 'DOVI configuration record', 'dv_profile' => 7,
               'bl_present_flag' => 1, 'el_present_flag' => 1, 'rpu_present_flag' => 1 }
    [nil, config.merge('dv_profile' => 8), *%w[bl el rpu].map { |key| config.merge("#{key}_present_flag" => 0) }].each do |bad|
      error = assert_raises(Problem) do
        task.verify_dolby_vision(@root, 'file', { 'side_data_list' => [bad].compact }, {}, 1, nil)
      end
      assert_match(/Profile 7/, error.message)
    end
    error = assert_raises(Problem) { task.verify_dolby_vision(@root, 'file', { 'side_data_list' => [config] }, {}, 1, nil) }
    assert_match(/opening frames/, error.message)
    packets = [0, 84, 42].flat_map { |pts| 3.times.map { |i| "#{i}, 0, #{pts}, 42, 123, 0xabcdef" } }
    assert_equal 3, task.check_dolby_packets(packets)
    [0, 1, 2].each do |i|
      assert_raises(Problem) { task.check_dolby_packets(packets - [packets[-1 - i]]) }
    end
    assert_raises(Problem) { task.check_dolby_packets(packets + [packets.last]) }
    assert_raises(Problem) { task.check_dolby_packets([]) }
  end

  def test_unverified_dolby_mkv_is_removed_without_an_hdr10_fallback
    VideoDiscFixture.playlist(@root, 0, ['00000'], start: 0, seconds: 60)
    base = { 'id' => '0x1011', 'index' => 0, 'codec_type' => 'video', 'codec_name' => 'hevc',
             'width' => 3840, 'height' => 2160, 'avg_frame_rate' => '24/1', 'tags' => { 'DURATION' => '00:01:00' } }
    source = { 'streams' => [base, base.merge('id' => '0x1015', 'index' => 1, 'width' => 1920)] }
    task = uhd_task
    task.define_singleton_method(:video_info) do |_, input, frames: nil|
      next({ 'frames' => [{}] }) if frames
      next source if input.last.end_with?('.m2ts')
      { 'streams' => [base], 'chapters' => [{ 'start_time' => 0 }], 'format' => { 'duration' => 60 } }
    end
    task.define_singleton_method(:merge_dolby_vision) { |_, _, file, *| File.write(file, 'HDR10 only') }
    task.define_singleton_method(:write_video) { |*| raise 'unexpected FFmpeg fallback' }
    error = assert_raises(EncoderError) { task.run }
    assert_match(/Profile 7/, error.message)
    assert_empty Dir.glob(File.join(@root, '**', '*.mkv'))
    assert_empty Dir.glob(File.join(@root, '*.partial'))
  end

  private

  def uhd_task(mode = 'ffmpeg_copy')
    cfg = @cfg.merge('video_formats' => { 'bluray_uhd' => mode }, 'paths' => { 'bluray_uhd_mkv' => @root })
    Task.new(@tools, @disc.merge(kind: 'bluray_uhd'), cfg, -> { false }, ->(_) {}) { |_| }
  end
end
