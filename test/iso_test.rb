# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require 'net/http'
require_relative '../app/web'
require_relative 'admin_client'

class IsoTest < Minitest::Test
  include RipStation
  LOCAL = 'D:\Images\Sample Film (2024).iso'
  UNC = '\\\\NAS\Videos\Kinofilm & Hörspiel [2024].ISO'

  def setup
    @dir = Dir.mktmpdir
    @device = Demo.new
    @station = Station.new(@dir, @device, {}, interval: 0.02, autostart: false)
    configure('drives' => [], 'retries' => 0)
    @station.define_singleton_method(:wait_for_drive) { |_, _, cancel, *| !cancel.call }
  end

  def teardown
    @web&.shutdown
    @thread&.join
    @station.stop
    FileUtils.remove_entry(@dir)
  end

  def configure(changes)
    @station.configure(@station.settings.current.merge(changes))
  end

  def drives
    @station.snapshot[:drives]
  end

  def wait_for
    Timeout.timeout(5) { sleep 0.01 until yield }
  end

  def succeed
    @device.define_singleton_method(:run) do |disc, cfg, _|
      suffix = Targets.mkv?(cfg, disc) ? '' : '.iso'
      { state: 'completed', path: Targets.directory(cfg, disc) + '\\Film' + suffix, message: 'Saved' }
    end
  end

  def jobs
    @station.jobs.fetch(:jobs)
  end

  def change(action, **data)
    @station.change_jobs(data.transform_keys(&:to_s).merge('action' => action))
  end

  def drive_tests(letter = 'Z')
    drive = @station.quality_drives.find { |d| d[:letter] == letter }
    { drive: letter, disc_key: drive.fetch(:disc_key), levels: [20, 17],
      options: { 'mode' => 'sbs', 'bd3d_test' => true, 'bd3d_test_minutes' => 1 } }
  end

  MOVIE = '\\\\NAS\Films\Sample 3D (2024)'
  DVD = 'D:\Movies\Sample DVD (2024)'

  def test_playlist_api_scopes_live_edits_and_preserves_partial_success_in_queue
    @web = Web.new(@station, port: 0, home: @dir)
    @thread = Thread.new { @web.start }
    http = AdminClient.setup(@web)
    headers = { 'X-RipStation' => '1', 'Content-Type' => 'application/json' }
    guest = Net::HTTP.new('127.0.0.1', @web.port, nil)
    assert_equal '401', guest.post('/api/playlist', '{}', headers).code
    assert_equal '401', guest.post('/api/playlist/skip', '{}', headers).code
    plans = %w[00001.mpls 00002.mpls].map { |name| BlurayIndex::Plan.new(name, false, [24, 1], [[]], 720, [0]) }
    selection = StereoTitles.new(plans, [])
    selection.claim('00001.mpls')
    done = Queue.new
    @device.define_singleton_method(:run) do |_, _, _, &report|
      report.call(stereo_titles: selection)
      done.pop
      { state: 'completed', stereo_warning: true, video_errors: true, video_incomplete: true, percent: 64.5,
        path: 'D:\Rips\Sample', message: '1 saved with errors' }
    end
    change('add', paths: [MOVIE], options: { 'mode' => 'sbs', 'bd3d_memory_gb' => 13 })
    assert_equal 13, jobs.first.dig(:options, 'bd3d_memory_gb')
    change('start')
    wait_for { drives.first&.key?(:playlists) }
    id = drives.first[:job_id]
    post = lambda do |job, name, selected|
      http.post('/api/playlist', JSON.generate(id: job, name: name, selected: selected), headers).code
    end
    assert_equal '422', post.call(id, '00001.mpls', false)
    assert_equal '422', post.call('a' * 24, '00002.mpls', false)
    assert_equal '422', post.call(id, '00002.mpls', 'false')
    assert_equal '200', post.call(id, '00002.mpls', false)
    refute drives.first[:playlists].last[:selected]
    assert_equal '200', post.call(id, '00002.mpls', true)
    assert drives.first[:playlists].last[:selected]
    skip = lambda do |job, name|
      http.post('/api/playlist/skip', JSON.generate(id: job, name: name), headers).code
    end
    assert_equal '422', skip.call('a' * 24, '00001.mpls')
    assert_equal '422', skip.call(id, '00002.mpls')
    assert_equal '422', skip.call(id, '../00001.mpls')
    assert_equal '200', skip.call(id, '00001.mpls')
    assert_equal 'skipping', drives.first[:playlists].first[:state]
    assert_equal '422', skip.call(id, '00001.mpls')
    assert_raises(StereoTitles::Skip) { selection.check_skip! }
    selection.interrupted(nil)
    assert selection.claim('00002.mpls')
    assert_equal '422', skip.call(id, '00001.mpls')
    selection.check_skip!(verified: true)
    assert_equal '422', skip.call(id, '00002.mpls')
    assert_equal %w[skipped completed], drives.first[:playlists].map { |t| t[:state] }
    done << true
    wait_for { jobs.first[:state] == 'completed' }
    assert_equal '422', post.call(id, '00002.mpls', false)
    assert_equal '422', skip.call(id, '00002.mpls')
    assert @station.journal.jobs.first[:stereo_warning]
    assert jobs.first[:stereo_warning]
    assert @station.journal.jobs.first[:video_errors]
    assert jobs.first[:video_errors]
    assert @station.journal.jobs.first[:video_incomplete]
    assert jobs.first[:video_incomplete]
    assert IsoQueue.new(@dir, @station.settings, @station.journal).jobs.first[:video_incomplete]
    assert_equal 1, @station.journal.counts['completed']
    assert IsoQueue.new(@dir, @station.settings, @station.journal).jobs.first[:stereo_warning]
  ensure
    done << true if done
  end

  def test_waiting_iso_movie_selection_is_persistent_and_scoped_to_one_job
    change('add', paths: [LOCAL, LOCAL], options: { 'mode' => 'iso' })
    id, other = jobs.map { |job| job[:id] }
    @station.instance_variable_set(:@demo, false)
    movies = @station.instance_variable_get(:@movies)
    matches = [{ name: 'Sample Film (1998)', poster: 'MV5abc@@' }, { name: 'Sample Film (2024)' }]
    movies.define_singleton_method(:imdb_choices) { |_| matches }
    movies.define_singleton_method(:poster) { |key| "image-#{key}" }
    assert_equal matches, @station.movie_search(id, 'Sample Film')
    assert_equal ['Sample Film (1998)', ''], jobs.map { |job| job.dig(:options, 'name') }
    assert_equal 'image-MV5abc@@', @station.movie_poster(id, 'MV5abc@@')
    assert_raises(Problem) { @station.movie_poster(other, 'MV5abc@@') }
    assert_raises(Problem) { @station.movie_poster(id, 'MV5other') }

    raw = 'Sample: Film (2024).iso - IMDb'
    assert_equal 'Sample - Film (2024).iso', @station.rename(id, raw, preview: true, title: true)[:name]
    assert_raises(Problem) { @station.rename(id, LOCAL, preview: false, title: true) }
    assert_equal 'Sample Film (1998)', jobs.first.dig(:options, 'name')
    @station.rename(id, raw, preview: false, title: true)
    refute_includes File.read(File.join(@dir, 'data', 'iso-jobs.json')), 'MV5abc@@'
    loaded = IsoQueue.new(@dir, @station.settings, @station.journal)
    assert_equal ['Sample: Film (2024)', ''], loaded.jobs.map { |job| job.dig(:options, 'name') }
    assert_empty drives
  end

  def test_movie_search_can_span_job_start_but_cannot_overwrite_a_newer_dashboard_edit
    configure('movie_naming' => 'off')
    change('add', paths: [LOCAL], options: { 'mode' => 'iso', 'name' => 'Original' })
    id = jobs.first[:id]
    @station.instance_variable_set(:@demo, false)
    @station.define_singleton_method(:attempt_copy) do |_, _, cancel, *|
      sleep 0.01 until cancel.call
      raise Cancelled, 'Cancelled'
    end
    # Perform the competing action while IMDb is still answering.
    search = lambda do |query|
      if query == 'First'
        change('start')
        wait_for { jobs.first[:state] == 'running' }
      else
        @station.rename(drives.first[:job_id], 'Dashboard', preview: false, title: true)
      end
      [{ name: "#{query} (2024)" }]
    end
    @station.instance_variable_get(:@movies).define_singleton_method(:imdb_choices) { |query| search.call(query) }
    @station.movie_search(id, 'First')
    assert_equal 'First (2024).iso', drives.first[:output_name]
    @station.rename(id, 'From queue', preview: false, title: true)
    assert_equal 'From queue', drives.first[:display_title]
    assert_raises(Problem) { @station.movie_search(id, 'Late') }
    assert_equal 'Dashboard', jobs.first.dig(:options, 'name')
    change('cancel', id: id, confirm: true)
    assert_raises(Problem) { @station.rename(id, 'Too late', preview: false, title: true) }
    wait_for { jobs.first[:state] == 'cancelled' }
    assert_raises(Problem) { @station.movie_search(id, 'Closed') }
  end

  def test_movie_roots_indexes_and_recursive_selection_are_unique_per_submission
    browser = FileBrowser.new(@dir, @station)
    sources = browser.job_sources([MOVIE, MOVIE + '\BDMV', MOVIE + '\BDMV\index.bdmv',
                                   DVD + '\VIDEO_TS\VIDEO_TS.IFO', DVD, DVD.downcase], true)[:sources]
    assert_equal [{ source: MOVIE, folder_kind: 'bluray_3d' }, { source: DVD, folder_kind: 'dvd_video' }], sources
    assert_equal 7, browser.job_sources(['\\\\NAS\Films', MOVIE], true)[:sources].length
    assert_equal 3, browser.job_sources(['\\\\NAS\Films'], false)[:sources].length
    assert_raises(SmbLoginRequired) { browser.job_sources(['\\\\Studio\Films'], true) }
    assert_raises(Problem) { browser.job_sources([DVD + '\BDMV'], true) }
    assert_raises(Problem) { browser.job_sources(['D:\Movies'], nil) }
    assert_raises(Problem) { browser.check_files([MOVIE + '\BDMV\index.bdmv']) }
    assert_raises(Problem) { change('add', paths: [MOVIE, 'D:\Films\..\Sample DVD (2024)'], options: {}) }
    assert_raises(Problem) { change('add', paths: [UNC, MOVIE], options: { 'mode' => 'iso' }) }
    assert_raises(Problem) { change('add', paths: [MOVIE, DVD], options: { 'mode' => 'sbs' }) }
    assert_empty jobs
    change('add', paths: [MOVIE + '\BDMV\index.bdmv', DVD + '\VIDEO_TS', LOCAL], options: {})
    assert_raises(Problem) { change('edit', id: jobs.first[:id], options: { 'mode' => 'iso' }) }
    loaded = IsoQueue.new(@dir, @station.settings, @station.journal)
    assert_equal [MOVIE, DVD, LOCAL], loaded.jobs.map { |job| job[:source] }
    expected = { 'bluray_3d' => 'mkv_2d', 'dvd_video' => 'mkv' }
    expected.each_with_index do |(kind, format), i|
      assert_equal format, loaded.config(loaded.jobs[i], kind)['video_formats'][kind]
    end
    assert_equal 'iso', loaded.config(loaded.jobs.last, 'dvd_video')['video_formats']['dvd_video']
  end

  def test_folder_workers_share_limits_and_cannot_mount_eject_or_replay_a_drive
    configure('max_copy_jobs' => 1)
    change('add', paths: [MOVIE, MOVIE, DVD, LOCAL], options: { 'mode' => 'mkv' })
    change('start')
    wait_for { drives.first&.dig(:percent).to_f.positive? }
    row = drives.first
    assert_equal [MOVIE, 'Sample 3D (2024)', 'Folder1', true], row.values_at(:folder, :label, :letter, :base_view)
    assert_equal %w[running waiting waiting waiting], jobs.map { |j| j[:state] }
    assert_equal row[:percent], jobs.first[:percent]
    assert_raises(Problem) { @station.command('eject', row[:letter]) }
    assert_raises(Problem) { @station.command('retry', row[:letter]) }
    assert_raises(Problem) { @station.eject_iso(row[:letter], LOCAL) }
    @station.movie_search(row[:job_id], 'Sample Film')
    assert_equal 'Sample Film (1998)', jobs.first[:display_title]
    @station.rename(row[:job_id], 'New Name (2024)', preview: false, title: true)
    assert_equal 'New Name (2024)', jobs.first[:display_title]
    configure('max_copy_jobs' => 2)
    wait_for { jobs[2][:state] == 'running' }
    assert_equal %w[running waiting running waiting], jobs.map { |j| j[:state] }
    assert_equal %w[Folder1 Folder2], drives.map { |d| d[:letter] }
    assert_empty @station.settings.current['drives']
    change('pause')
    @station.command('cancel', 'Folder1')
    change('cancel', id: jobs[2][:id], confirm: true)
    wait_for { drives.empty? }
    assert_equal %w[cancelled waiting cancelled waiting], jobs.map { |j| j[:state] }
    assert_operator @station.jobs[:delay], :>=, 4
    assert_equal ['V'], @device.mounted_drives
    paths = JobLog.paths(@station.journal.folder, row[:log_id])
    assert_equal paths, JobLog.paths(@station.journal.folder, 'Folder1')
    assert_includes JobLog.tail(paths), MOVIE
    change('retry', id: jobs.first[:id])
    assert_equal 'bluray_3d', jobs.first[:folder_kind]
  end

  def test_3d_folder_series_keeps_hardware_quality_and_time_limit
    options = { 'mode' => 'sbs', 'bd3d_test' => true, 'bd3d_test_minutes' => 2, 'sbs' => 'full',
                'bd3d_encoder' => 'qsv', 'bd3d_codec' => 'h265' }
    assert_raises(Problem) { change('series', path: DVD, levels: [21, 17], options: options) }
    change('series', path: MOVIE + '\BDMV', levels: [21, 17], options: options)
    assert_equal [21, 17], jobs.map { |j| j.dig(:options, 'bd3d_icq') }
    assert_equal [MOVIE, MOVIE], jobs.map { |j| j[:source] }
    id = jobs.first[:id]
    @station.movie_search(id, 'Sample Film')
    title = 'Sample Film (1998)'
    preview = @station.rename(id, title, preview: true, title: true)[:name]
    assert_equal 'Sample Film (1998).FSBS.H265.QSV.ICQ21.Balanced.TEST.3D.SBS.mkv', preview
    assert_equal '', jobs.last.dig(:options, 'name')
    change('start')
    wait_for { drives.first&.dig(:preview) }
    assert_equal 2, drives.first[:test_minutes]
    assert_equal 'max_encode_jobs', drives.first[:pool]
    assert_includes drives.first[:stereo_profile], 'Intel QSV'
    wait_for { jobs.first[:state] == 'completed' }
    assert jobs.first[:path].end_with?(preview)
    assert_raises(Problem) { @station.rename(id, 'Too late', preview: false, title: true) }
    assert_equal 'waiting', jobs.last[:state]
    assert_equal ['V'], @device.mounted_drives
  end

  def test_2d_series_on_loaded_dvd_iso_and_3d_folder_preserves_only_the_requested_tests
    @device.insert('Z', 'dvd_video', 'Sample')
    source = drive_tests
    assert_raises(Problem) { change('series', **source) }
    options = { 'mode' => 'ffmpeg_encode', 'video2d_test' => true, 'video2d_test_minutes' => 2,
                'video2d_encoder' => 'qsv', 'video2d_codec' => 'h265', 'video2d_memory_gb' => 6 }
    change('series', **source.merge(options: options))
    [LOCAL, MOVIE].each { |path| change('series', path: path, levels: [20, 17], options: options) }
    assert_equal 'dvd_video', jobs.first[:source_kind]
    assert_raises(Problem) { change('edit', id: jobs.first[:id], options: options.merge('video2d_test' => false)) }
    assert_raises(Problem) { change('edit', id: jobs.first[:id], options: source[:options]) }
    configure('video2d_memory_gb' => 4, 'video2d_codec' => 'h264')
    restored = IsoQueue.new(@dir, @station.settings, @station.journal)
    assert_equal 6, restored.jobs.size
    restored.jobs.each_with_index do |row, i|
      kind = %w[dvd_video bluray_video bluray_3d][i / 2]
      cfg = restored.config(row, kind)
      assert_equal [true, 2, 6, false], cfg.values_at('video2d_test', 'video2d_test_minutes', 'video2d_memory_gb', 'bd3d_test')
      assert_equal 'max_encode_jobs', Targets.pool(cfg, kind: kind)
      assert_equal ".2D.H265.QSV.ICQ#{i.even? ? 20 : 17}.Balanced.TEST.mkv", restored.title_suffix(row)
    end
    assert_raises(Problem) { restored.config(restored.jobs[2], 'vcd') }
    change('start')
    wait_for { drives.any? { |row| row[:preview] } }
    active = drives.select { |row| row[:preview] }
    assert_equal ['Z'], active.map { |row| row[:letter] }
    assert_equal 2, active.first[:test_minutes]
    assert_includes active.first[:stereo_profile], '2D · H.265 · Intel QSV · ICQ 20'
  end

  def test_lossless_and_compressed_jobs_have_separate_live_limits
    configure('max_copy_jobs' => 1, 'max_encode_jobs' => 1, 'video2d_test' => true)
    change('add', paths: [MOVIE, DVD], options: { 'mode' => 'ffmpeg_copy' })
    change('add', paths: [LOCAL], options: { 'mode' => 'ffmpeg_encode', 'video2d_test' => false })
    change('start')
    wait_for { jobs.last[:state] == 'running' }
    assert_equal %w[running waiting running], jobs.map { |j| j[:state] }
    assert_equal %w[max_copy_jobs max_encode_jobs], drives.map { |d| d[:pool] }.sort
    assert drives.none? { |row| row[:preview] }
    assert drives.find { |row| row[:folder] }[:base_view]
    configure('max_copy_jobs' => 2)
    wait_for { jobs[1][:state] == 'running' }
    assert_equal 2, drives.count { |row| row[:pool] == 'max_copy_jobs' }
  end

  def test_missing_folder_at_start_fails_without_mounting
    change('add', paths: [DVD], options: {})
    @station.stop
    file = File.join(@dir, 'data', 'iso-jobs.json')
    data = JSON.parse(File.read(file))
    data['jobs'].first['source'] = 'D:\Movies\Missing'
    File.write(file, JSON.generate(data))
    @station = Station.new(@dir, @device, {}, interval: 0.02, autostart: false)
    assert_equal 'waiting', jobs.first[:state]
    change('start')
    wait_for { jobs.first[:state] == 'failed' }
    assert_includes jobs.first[:message], 'folder missing or changed'
    assert_equal ['V'], @device.mounted_drives
    refute @station.jobs[:running]
  end

  def test_drive_series_uses_one_loaded_disc_for_all_levels_and_releases_temporary_monitor
    @device.insert('Z', 'bluray_3d', 'Sample')
    runs = []
    @device.define_singleton_method(:run) do |disc, cfg, _|
      runs << [disc[:id], cfg['bd3d_test_minutes'], cfg['bd3d_crf'], Targets.preview?(cfg, disc)]
      { state: 'completed', path: 'Sample' + Output.suffix(cfg, disc), message: 'Saved' }
    end
    source = drive_tests
    change('series', **source)
    assert_equal ['Z'], drives.map { |d| d[:letter] }
    assert_empty @station.settings.current['drives']
    assert_equal %w[Z Z], jobs.map { |j| j[:source_drive] }
    assert_raises(Problem) { @station.command('eject', 'Z') }
    assert_raises(Problem) { change('edit', id: jobs.first[:id], options: { 'mode' => 'iso' }) }
    assert_empty runs
    configure('max_encode_jobs' => 2, 'eject_success' => true)
    change('start')
    wait_for { jobs.first[:state] == 'completed' }
    assert_equal 'waiting', jobs.last[:state]
    assert_operator @station.jobs[:delay], :>=, 4
    Timeout.timeout(8) { sleep 0.02 until jobs.last[:state] == 'completed' }
    id = @device.probe('Z').last.fetch(:id)
    assert_equal [[id, 1, 20, true], [id, 1, 17, true]], runs
    assert_equal ['V'], @device.mounted_drives
    assert_empty drives
    refute @station.jobs[:running]
    change('retry', id: jobs.first[:id])
    assert_equal 'Z', jobs.first[:source_drive]
    change('remove', id: jobs.first[:id])
    assert_empty drives
  end

  def test_drive_series_validates_source_and_detects_a_swap_after_restart
    @device.insert('Z', 'bluray_3d')
    data = drive_tests
    assert_raises(Problem) { change('series', **data, path: LOCAL) }
    assert_raises(Problem) { change('series', **data, drive: 'C:') }
    assert_raises(Problem) { change('series', **data, drive: 'X') }
    assert_raises(Problem) { change('series', **data, disc_key: 'bad') }
    assert_empty jobs
    change('series', **data)
    @station.stop
    @device.eject('Z')
    @device.insert('Z', 'bluray_3d')
    @station = Station.new(@dir, @device, {}, interval: 0.02, autostart: false)
    assert_equal %w[Z Z], jobs.map { |j| j[:source_drive] }
    @station.start
    change('start')
    wait_for { jobs.all? { |job| job[:state] == 'failed' } }
    assert_match(/disc missing or changed/i, jobs.first[:message])
    assert_empty @station.journal.jobs
    assert_empty drives
  end

  def test_removing_last_pending_drive_test_releases_the_disc_without_starting_a_normal_rip
    @station.command('pause')
    @device.insert('Z', 'bluray_3d')
    configure('drives' => ['Z'])
    change('series', **drive_tests)
    jobs.each { |job| change('remove', id: job[:id]) }
    @station.command('resume')
    wait_for { drives.first[:state] == 'skipped' }
    refute drives.first[:batch_id]
    assert_empty @station.journal.jobs
    @station.command('eject', 'Z')
    wait_for { drives.first[:state] == 'empty' }
  end

  def test_paused_monitored_drive_does_not_fall_through_to_full_rip
    @station.command('pause')
    @device.insert('Z', 'bluray_3d')
    configure('drives' => ['Z'])
    data = drive_tests
    change('series', **data)
    change('remove', id: jobs.last[:id])
    change('start')
    wait_for { drives.first[:batch_id] }
    assert_equal 'waiting', jobs.first[:state]
    @station.command('resume')
    wait_for { jobs.first[:state] == 'running' }
    assert drives.first[:preview]
    assert_equal 'In use', @station.quality_drives.find { |d| d[:letter] == 'Z' }[:reason]
    @station.command('cancel', 'Z')
    wait_for { jobs.first[:state] == 'cancelled' }
    sleep 0.1
    assert_equal 'cancelled', drives.first[:state]
    assert_equal 1, @station.journal.jobs.size
    assert @device.probe('Z').last
  end

  def test_direct_test_keeps_a_manually_mounted_drive_and_uses_the_queued_suffix
    @station.command('pause')
    iso = 'D:\Images\Sample 3D.iso'
    letter = @station.mount_iso(iso)[:letter]
    data = drive_tests(letter)
    data[:options]['bd3d_half_suffix'] = '.custom.SBS'
    change('series', **data)
    change('remove', id: jobs.last[:id])
    assert_raises(Problem) { @station.eject_iso(letter, iso) }
    @station.command('resume')
    change('start')
    wait_for { jobs.first[:state] == 'completed' }
    assert jobs.first[:path].end_with?('.TEST.custom.SBS.mkv')
    assert_equal iso, @device.iso_image(letter)[:path]
    refute drives.first[:batch_id]
    @station.eject_iso(letter, iso)
    assert_empty drives
  end

  def test_drive_tests_and_iso_jobs_share_the_same_3d_limit
    @device.insert('Z', 'bluray_3d')
    @device.define_singleton_method(:run) do |_, _, cancel|
      sleep 0.02 until cancel.call
      raise Cancelled, 'Cancelled'
    end
    change('series', **drive_tests)
    change('add', paths: ['D:\Images\Sample 3D.iso'], options: { 'mode' => 'sbs', 'bd3d_test' => true })
    change('start')
    wait_for { jobs.first[:state] == 'running' }
    assert_equal %w[running waiting waiting], jobs.map { |job| job[:state] }
    configure('max_encode_jobs' => 2)
    wait_for { jobs.last[:state] == 'running' }
    assert_equal %w[running waiting running], jobs.map { |job| job[:state] }
    assert_equal 'Z', jobs.first[:letter]
    refute_equal 'Z', jobs.last[:letter]
    change('pause')
    change('cancel', id: jobs.first[:id], confirm: true)
    wait_for { jobs.first[:state] == 'cancelled' }
    assert_equal 'running', jobs.last[:state]
  end

  def test_old_3d_queue_keeps_destination_and_uses_automatic_encoding
    change('add', paths: [LOCAL], options: { 'destination' => 'D:\Stereo' })
    @station.stop
    path = File.join(@dir, 'data', 'iso-jobs.json')
    data = JSON.parse(File.read(path))
    data['jobs'].first['settings']['video_formats']['bluray_3d'] = 'desktop'
    %w[settings options].each { |key| data['jobs'].first[key] = data['jobs'].first[key].except(*BD3D::OPTIONS.keys) }
    File.write(path, JSON.generate(data))
    @station = Station.new(@dir, @device, {}, autostart: false)
    assert_equal 'mkv', jobs.first[:default_3d]
    assert_equal 'cpu', jobs.first.dig(:options, 'bd3d_encoder')
    assert_equal 'D:\Stereo', jobs.first.dig(:options, 'destination')
  end

  def test_persistent_iso_list_order_and_frozen_settings
    limits = %w[max_copy_jobs max_encode_jobs]
    assert_equal [4, 1], @station.settings.current.values_at(*limits)
    limits.each do |key|
      [0, 1.5, 11].each { |bad| assert_raises(Problem) { configure(key => bad) } }
      configure(key => 10)
    end
    assert_raises(Problem) { change('add', paths: [UNC, 'D:\Bad.bat'], options: {}) }
    assert_raises(Problem) { change('add', paths: [UNC], options: { 'bd3d_crf' => 80 }) }
    assert_empty jobs
    change('add', paths: [UNC, UNC, LOCAL], options: {})
    assert_equal 3, jobs.map { |job| job[:id] }.uniq.size
    last = jobs.last[:id]
    change('move', id: last, direction: -1)
    assert_equal [UNC, LOCAL, UNC], jobs.map { |j| j[:source] }
    change('remove', id: jobs.last[:id])
    change('edit', id: last, options: { 'mode' => 'mkv', 'name' => 'Sample: Film (2024)' })
    configure('min_minutes' => 45)
    @station.stop
    @station = Station.new(@dir, @device, {}, interval: 0.02, autostart: false)
    assert_equal [UNC, LOCAL], jobs.map { |j| j[:source] }
    assert_equal 'Sample: Film (2024)', jobs.last.dig(:options, 'name')
    assert_equal 10, jobs.last.dig(:options, 'min_minutes')
    assert_equal 'auto', jobs.first.dig(:options, 'mode')
    refute @station.jobs[:running]
  end

  def test_series_creates_only_bounded_clips_with_distinct_names_and_preserves_settings
    source = 'D:\Sample 3D.iso'
    options = { 'mode'=>'sbs', 'sbs'=>'full', 'bd3d_codec'=>'h265', 'bd3d_encoder'=>'qsv',
                'bd3d_preset'=>'quality', 'bd3d_test'=>true, 'bd3d_test_minutes'=>2, 'name'=>'Sample' }
    before = @station.settings.current.dup
    [[], [10], [10,10], [0,5], [5,52], [5,'9'], [5,6.1], nil].each do |bad|
      assert_raises(Problem) { change('series', path: source, levels: bad, options: options) }
    end
    [{ 'mode'=>'auto' },{ 'bd3d_test'=>false },{ 'bd3d_test_minutes'=>0 }].each do |bad|
      assert_raises(Problem) { change('series', path: source, levels: [1,2], options: options.merge(bad)) }
    end
    assert_empty jobs
    change('series', path: source, levels: [19,17,15], options: options)
    assert_equal before, @station.settings.current
    assert_equal [19,17,15], jobs.map { |j| j.dig(:options, 'bd3d_icq') }
    assert_equal [source]*3, jobs.map { |j| j[:source] }
    assert_raises(Problem) { change('edit', id: jobs.first[:id], options: options.merge('bd3d_test'=>false)) }
    loaded = IsoQueue.new(@dir, @station.settings, @station.journal)
    assert_raises(Problem) { loaded.config(loaded.jobs.first, 'bluray_video') }
    names = loaded.jobs.map do |row|
      cfg = loaded.config(row,'bluray_3d')
      assert cfg['bd3d_test']
      assert_equal 2, cfg['bd3d_test_minutes']
      suffix = Output.suffix(cfg, {kind:'bluray_3d'})
      Output.filename('Sample'+suffix, suffix)
    end
    assert_equal [19,17,15].map { |n| "Sample.FSBS.H265.QSV.ICQ#{n}.Quality.TEST.3D.SBS.mkv" }, names
    change('start')
    wait_for { jobs.first[:state] == 'completed' }
    change('pause')
    assert jobs.first[:path].end_with?(names.first)
    change('retry', id: jobs.first[:id])
    assert jobs.first[:series]
  end

  def test_queue_and_drive_count_down_the_same_estimate_between_measurements
    now = 0.0
    @station.define_singleton_method(:clock) { now }
    @device.define_singleton_method(:run) do |_, _, cancel, &progress|
      progress.call(phase: 'Reading', timing: { total: 1_000, partial: true }, position: 0)
      now = 10.0
      progress.call(phase: 'Reading', percent: 3, bytes: 100, position: 100)
      sleep 0.01 until cancel.call
      raise Cancelled, 'Cancelled'
    end
    change('add', paths: [LOCAL], options: { 'mode' => 'mkv' })
    change('start')
    wait_for { jobs.first[:percent] == 3 }
    [10, 12, 14].each do |second|
      now = second
      [drives.first, jobs.first].each do |row|
        assert_equal 100 - second, row[:eta]
        assert row[:eta_step]
        assert_empty row.keys & %i[timer timing position]
      end
    end
    now = 40
    assert_nil jobs.first[:eta]
    assert_nil drives.first[:eta]
    refute_includes File.read(File.join(@dir, 'data', 'iso-jobs.json')), '"eta"'
  end

  def test_repeated_iso_releases_drive_and_waits_five_seconds_before_next_mount
    succeed
    change('add', paths: [LOCAL, LOCAL], options: { 'mode' => 'mkv', 'destination' => 'D:\Out', 'name' => 'Sample (2024)' })
    change('start')
    wait_for { jobs.first[:state] == 'completed' }
    assert_empty drives
    assert_equal 'waiting', jobs.last[:state]
    assert_operator @station.jobs[:delay], :>=, 4
    first = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    Timeout.timeout(8) { sleep 0.02 until jobs.last[:state] == 'completed' }
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - first, :>=, 4.9
    assert_equal ['D:\Out\Sample (2024)'] * 2, jobs.map { |j| j[:path] }
    assert_equal ['V'], @device.mounted_drives
    refute @station.jobs[:running]
    assert_equal 2, @station.journal.jobs.size
  end

  def test_one_video_encode_and_four_copies_across_drives_folders_and_images
    @device.define_singleton_method(:run) do |_, _, cancel|
      sleep 0.02 until cancel.call
      raise Cancelled, 'Cancelled'
    end
    @device.insert('Z', 'bluray_3d')
    configure('drives' => %w[X Y Z], 'format' => 'mp3', 'video_formats' => { 'bluray_3d' => 'mkv' })
    wait_for { drives.count { |d| d[:state] == 'running' } == 3 }
    assert_equal %w[audio bluray_video], drives.select { |d| d[:pool] == 'max_copy_jobs' }.map { |d| d[:kind] }.sort
    change('add', paths: [LOCAL], options: { 'mode' => 'ffmpeg_encode', 'video2d_test' => true })
    change('add', paths: [DVD], options: { 'mode' => 'mkv' })
    change('add', paths: [MOVIE], options: { 'mode' => 'ffmpeg_copy' })
    change('add', paths: [UNC], options: { 'mode' => 'iso' })
    change('start')
    wait_for { jobs[2][:state] == 'running' }
    assert_equal %w[waiting running running waiting], jobs.map { |job| job[:state] }
    assert_equal({ 'max_copy_jobs' => 4, 'max_encode_jobs' => 1 }, drives.map { |d| d[:pool] }.tally)
    assert_equal({ active: 1, limit: 1 }, @station.jobs[:encode])
    assert_equal({ active: 4, limit: 4 }, @station.jobs[:copy])
    configure('max_encode_jobs' => 2)
    wait_for { jobs.first[:state] == 'running' }
    assert_equal 'waiting', jobs.last[:state]
    assert_equal 2, drives.count { |d| d[:pool] == 'max_encode_jobs' }
    configure('max_encode_jobs' => 1, 'max_copy_jobs' => 5)
    wait_for { jobs.last[:state] == 'running' }
    assert_equal({ 'max_copy_jobs' => 5, 'max_encode_jobs' => 2 }, drives.map { |d| d[:pool] }.tally)
    assert_equal({ active: 2, limit: 1 }, @station.jobs[:encode])
  end

  def test_parallel_slots_shared_with_physical_drives_and_live_limits
    @device.define_singleton_method(:run) do |_, _, cancel|
      sleep 0.02 until cancel.call
      raise Cancelled, 'Cancelled'
    end
    @device.insert('Z', 'bluray_3d')
    configure('drives' => %w[X Z], 'max_copy_jobs' => 2,
              'video_formats' => { 'bluray_video' => 'mkv', 'bluray_3d' => 'mkv' })
    wait_for { drives.count { |d| d[:state] == 'running' } == 2 }
    change('add', paths: ['D:\Film 3D.iso'], options: { 'mode' => 'sbs', 'sbs' => 'full' })
    change('add', paths: [LOCAL, UNC], options: { 'mode' => 'mkv' })
    change('start')
    wait_for { jobs[1][:state] == 'running' }
    assert_equal %w[waiting running waiting], jobs.map { |j| j[:state] }
    change('pause')
    configure('max_encode_jobs' => 2)
    assert_equal 'waiting', jobs.first[:state]
    assert_equal 'running', jobs[1][:state]
    change('start')
    wait_for { jobs.first[:state] == 'running' }
    assert_equal %w[running running waiting], jobs.map { |j| j[:state] }
    row = drives.find { |d| d[:batch_id] == jobs.first[:id] }
    assert row[:mounted]
    assert_equal 'bluray_3d', row[:kind]
    assert_raises(Problem) { change('remove', id: jobs.first[:id]) }
    assert_raises(Problem) { change('cancel', id: jobs.first[:id], confirm: false) }
    @station.rename(row[:job_id], 'New Name (2024)', preview: false)
    assert_equal 'New Name (2024)', jobs.first[:display_title]
    change('cancel', id: jobs.first[:id], confirm: true)
    wait_for { jobs.first[:state] == 'cancelled' }
    refute_includes @device.mounted_drives, row[:letter]
    assert_equal 'running', jobs[1][:state]
  end

  def test_interrupted_jobs_restart_with_saved_duration_but_completed_titles_are_never_replayed
    queue = IsoQueue.new(@dir, @station.settings, @station.journal)
    queue.edit('action' => 'add', 'paths' => ['D:\Film 3D.iso', 'D:\Film 3D.iso'],
               'options' => { 'mode' => 'sbs', 'bd3d_test' => true, 'bd3d_test_minutes' => 3,
                              'bd3d_encoder' => 'nvenc', 'bd3d_quality' => 'custom', 'bd3d_cq' => 17, 'bd3d_preset' => 'speed' })
    queue.jobs.each { |row| row.merge!(state: 'running', letter: 'G', job_id: SecureRandom.hex(12)) }
    queue.edit('action' => 'start')
    @station.journal.finish(job_id: queue.jobs.first[:job_id], state: 'completed', path: 'D:\Rips\Film.TEST.mkv')
    loaded = IsoQueue.new(@dir, @station.settings, @station.journal)
    assert loaded.running
    assert_equal %w[completed waiting], loaded.jobs.map { |job| job[:state] }
    assert_nil loaded.jobs.last[:letter]
    configure('bd3d_encoder' => 'amf')
    cfg = loaded.config(loaded.jobs.last, 'bluray_3d')
    assert_equal 3, cfg['bd3d_test_minutes']
    assert_includes BD3D.profile(cfg), 'NVIDIA NVENC · CQ 17 · Speed'
  end

  def test_invalid_layout_fails_and_releases_the_temporary_drive
    change('add', paths: [LOCAL], options: { 'mode' => 'sbs' })
    change('start')
    wait_for { jobs.first[:state] == 'failed' }
    assert_includes jobs.first[:message], 'requires a 3D Blu-ray'
    assert_equal ['V'], @device.mounted_drives
    assert_empty drives
    change('retry', id: jobs.first[:id])
    assert_equal 'waiting', jobs.first[:state]
    change('remove', id: jobs.first[:id])
    assert_empty jobs
  end

  def test_encoder_error_skips_retries_and_keeps_the_selected_profile
    calls = []
    @device.define_singleton_method(:run) do |_, cfg, _|
      calls << cfg['bd3d_encoder']
      raise RipStation::EncoderError, 'Intel QSV · Driver unavailable'
    end
    configure('retries' => 3, 'bd3d_encoder' => 'qsv', 'video_formats' => { 'bluray_3d' => 'mkv' })
    change('add', paths: [@device.iso_image('V')[:path]], options: {})
    configure('bd3d_encoder' => 'cpu')
    change('start')
    wait_for { jobs.first[:state] == 'failed' }
    assert_equal ['qsv'], calls
    assert_includes jobs.first[:message], 'Intel QSV'
    assert @station.journal.recent.any? { |e| e[:level] == 'error' && e[:message].include?('Driver unavailable') }
  end

  def test_automatic_batch_uses_saved_profile_and_keeps_explorer_mount
    @device.define_singleton_method(:run) do |disc, cfg, _|
      raise 'Unexpected format' if !Targets.mkv?(cfg, disc) || cfg['bd3d_codec'] != 'h265'
      { state: 'completed', path: Targets.directory(cfg, disc) + '\\Film', message: 'Saved' }
    end
    configure('video_formats' => { 'bluray_3d' => 'mkv' }, 'bd3d_codec' => 'h265')
    change('add', paths: [@device.iso_image('V')[:path]], options: {})
    configure('video_formats' => { 'bluray_3d' => 'iso' }, 'bd3d_codec' => 'h264')
    change('start')
    wait_for { jobs.first[:state] == 'completed' }
    assert_includes jobs.first[:path], 'bluray_3d_mkv'
    assert_equal ['V'], @device.mounted_drives
    assert_empty drives
  end

  def test_literal_iso_path
    assert_equal UNC, IsoImages.path(%("#{UNC}"))
    assert_equal LOCAL, IsoImages.path(LOCAL.tr('\\', '/'))
    assert_equal 'C:\\', IsoImages.path('C:\\', folder: true)
    assert_equal '\\\\nas\videos', IsoImages.path('\\\\nas\videos', folder: true)
    [nil, 2, '', 'file.iso', 'A:movie.iso', 'C:\x\..\file.iso', 'file:///C:/test.iso', '\\\\nas\share.iso',
     '\\\\.\X:\test.iso', '\\\\?\C:\a.iso', 'C:\test.iso:other.iso', 'C:\*.iso', 'C:\test.img',
     'C:\aux.iso', 'C:\NUL\x.iso', 'C:\test.iso\\'].each do |bad|
      assert_raises(Problem, bad.inspect) { IsoImages.path(bad) }
    end
    assert_raises(Problem) { @station.browse_isos('', -1) }
  end

  def test_api_requires_admin_and_confirmation_and_handles_unc_from_proxy
    @web = Web.new(@station, port: 0, home: @dir)
    @thread = Thread.new { @web.start }
    http = AdminClient.setup(@web)
    headers = { 'X-RipStation' => '1', 'Content-Type' => 'application/json', 'X-Real-IP' => '192.168.1.1' }
    guest = Net::HTTP.new('127.0.0.1', @web.port, nil)
    post = ->(action, params) { http.post("/api/iso/#{action}", JSON.generate(params), headers) }
    assert_equal '401', guest.get('/api/jobs').code
    assert_equal '401', guest.post('/api/jobs', '{}', headers).code
    assert_empty JSON.parse(http.get('/api/jobs').body).fetch('jobs')
    assert_equal '200', http.post('/api/jobs', JSON.generate(action: 'add', paths: [UNC, UNC], options: {}), headers).code
    assert_equal [UNC, UNC], JSON.parse(http.get('/api/jobs').body).fetch('jobs').map { |j| j.fetch('source') }
    assert_equal 3, JSON.parse(post.call('scan', path: 'D:\\', recursive: true).body).fetch('paths').size
    %w[browse inspect mount eject scan].each do |action|
      assert_equal '401', guest.post("/api/iso/#{action}", '{}', headers).code
    end
    root = JSON.parse(post.call('browse', path: '', offset: 0).body)
    assert_equal ['V'], root['other_drives']
    assert_equal 'D:\\', root['entries'].first['name']
    assert_equal '422', post.call('mount', path: 'image.iso').code
    @station.command('pause')
    result = JSON.parse(post.call('mount', path: UNC).body)
    assert result['paused']
    letter = result.fetch('letter')
    wait_for { drives.first[:state] == 'ready' }
    assert_equal UNC, drives.first[:image_path]
    assert_equal '422', post.call('mount', path: UNC.downcase).code
    configure('drives' => [letter])
    assert_empty @station.settings.current['drives']
    refute_includes @station.mounted_drives, letter
    @station.command('eject_all')
    assert_equal UNC, JSON.parse(post.call('inspect', drive: letter).body)['path']
    assert_equal '422', post.call('eject', drive: letter, path: UNC, confirm: false).code
    assert_equal '422', post.call('eject', drive: letter, path: LOCAL, confirm: true).code
    assert_equal '200', post.call('eject', drive: letter, path: UNC, confirm: true).code
    assert_empty drives
    assert_equal ['V'], @device.mounted_drives
  end

  def test_parallel_success_keeps_history_and_reuses_letter_without_persisting
    succeed
    configure('video_formats' => { 'bluray_3d' => 'mkv_2d' })
    @station.command('pause')
    [LOCAL, 'D:\Images\Film 3D.iso'].each { |path| @station.mount_iso(path) }
    wait_for { drives.size == 2 && drives.all? { |d| d[:state] == 'ready' } }
    @station.command('resume')
    wait_for { drives.empty? }
    paths = @station.journal.jobs.map { |job| job[:path] }
    assert paths.any? { |path| path.end_with?('bluray_video_mkv\Film') }
    assert paths.any? { |path| path.end_with?('bluray_video\Film.iso') }
    @station.mount_iso(LOCAL)
    wait_for { drives.empty? }
    assert_equal 3, @station.journal.jobs.size
    assert_equal ['V'], @device.mounted_drives
    assert_empty @station.settings.current['drives']
  end

  def test_failure_and_cancellation_keep_drive_until_confirmation
    @device.define_singleton_method(:run) { |*| raise Problem, 'Copy failed' }
    drive = @station.mount_iso(LOCAL)[:letter]
    wait_for { drives.first[:state] == 'failed' }
    assert @device.drive_present?(drive)
    @device.define_singleton_method(:run) do |_, _, cancel|
      sleep 0.01 until cancel.call
      raise Cancelled, 'Cancelled'
    end
    @station.command('retry', drive)
    wait_for { drives.first[:state] == 'running' }
    assert_raises(Problem) { @station.eject_iso(drive, LOCAL) }
    @station.command('cancel', drive)
    wait_for { drives.first[:state] == 'cancelled' }
    assert @device.drive_present?(drive)
    @station.eject_iso(drive, LOCAL)
    assert_empty drives
  end

  def test_automatic_eject_failure
    succeed
    @device.define_singleton_method(:unmount_iso) { |*| raise Problem, 'Image busy' }
    @station.mount_iso(LOCAL)
    wait_for { drives.first[:state] == 'completed' }
    assert @station.journal.recent.any? { |event| event[:message].include?('Automatic ISO eject failed') }
    assert_equal 'completed', @station.journal.jobs.first[:state]
  end

  def test_already_mounted_image_is_never_auto_ejected
    succeed
    path = @station.iso_image('V')[:path]
    refute @station.mount_iso(path)[:created]
    wait_for { drives.first[:state] == 'completed' }
    refute drives.first[:auto_eject]
    assert @device.drive_present?('V')
    @station.eject_iso('V', path)
    assert_empty drives
    assert_empty @device.mounted_drives
  end

  def test_eject_windows_image_without_mounting_in_ripstation
    path = @station.iso_image('V')[:path]
    assert_raises(Problem) { @station.eject_iso('V', LOCAL) }
    assert_raises(Problem) { @station.eject_iso('X', LOCAL) }
    @station.eject_iso('V', path)
    assert_empty @device.mounted_drives
  end

  def test_manual_eject_removes_only_selected_virtual_drive
    @station.command('pause')
    configure('drives' => %w[V Z])
    wait_for { drives.any? { |row| row[:mounted] } }
    @station.eject_iso('V', @station.iso_image('V')[:path])
    assert_equal ['Z'], @station.settings.current['drives']
    assert_equal ['Z'], drives.map { |row| row[:letter] }
  end

  def test_external_unmount_removes_temporary_row
    @station.command('pause')
    letter = @station.mount_iso(LOCAL)[:letter]
    @device.unmount_iso(letter, LOCAL)
    wait_for { drives.empty? }
  end

  def test_windows_replacement_is_neither_ripped_nor_ejected
    @station.command('pause')
    letter = @station.mount_iso(LOCAL)[:letter]
    # Simulate another file on the same letter with identical disc metadata.
    @device.define_singleton_method(:iso_image) { |drive| { letter: drive, path: UNC } }
    @station.command('resume')
    wait_for { drives.empty? }
    assert @device.drive_present?(letter)
    assert_equal 'failed', @station.journal.jobs.first[:state]
    assert_match(/replaced/, @station.journal.jobs.first[:message])
  end

  def test_2d_mkv_is_specific_to_3d_discs
    configure('video_formats' => { 'bluray_3d' => 'mkv_2d' })
    assert_equal 'mkv_2d', Settings.new(@dir).current['video_formats']['bluray_3d']
    assert_raises(Problem) { configure('bd3d_test' => true) }
    assert_raises(Problem) { configure('video_formats' => { 'bluray_video' => 'mkv_2d' }) }
  end
end
