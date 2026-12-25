# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../app/web'
require_relative 'admin_client'

class BackupTest < Minitest::Test
  include RipStation

  def setup
    @dir = Dir.mktmpdir('station backup ')
    device = Object.new
    def device.available = []
    def device.mounted_drives = []
    @station = Station.new(@dir, device, {}, autostart: false)
    @journal, @settings = @station.journal, @station.settings
    @recovery = File.join(@dir, 'backups', 'before-import.json')
    @launcher = File.join(@journal.folder, 'launcher.log')
  end

  def teardown
    @web&.shutdown
    @thread&.join
    @station.stop
    FileUtils.remove_entry(@dir)
  end

  def job(state, time = Time.now)
    { time: time.iso8601, drive: 'Y', kind: 'dvd_video', label: 'König', duration: 12.5,
      message: 'Test', state: state, size: 12_288, bytes: 12_288, path: 'D:\Filme\König.iso' }
  end

  def export(history: false, logs: false)
    JSON.parse(@station.export_backup(history: history, logs: logs))
  end

  def restore(doc)
    review = @station.preview_backup(doc, local: true)
    @station.restore_backup(review[:token], local: true)
  end

  def test_2d_profile_round_trip_and_compatibility_with_earlier_backups
    @station.configure({ 'video2d_encoder' => 'nvenc', 'video2d_cq' => 17, 'max_copy_jobs' => 3,
                         'video_formats' => { 'bluray_uhd' => 'ffmpeg_encode' } })
    doc = export
    @station.configure({ 'video2d_encoder' => 'cpu' })
    restore(doc)
    assert_equal 'ffmpeg_encode', @settings.current['video_formats']['bluray_uhd']
    assert_equal ['nvenc', 17, 3], @settings.current.values_at('video2d_encoder', 'video2d_cq', 'max_copy_jobs')
    doc['settings'] = doc['settings'].except(*Video2D::OPTIONS.keys, 'max_copy_jobs', 'max_encode_jobs')
    doc['settings']['video_formats']['bluray_uhd'] = 'mkv'
    restore(doc)
    assert_equal 'mkv', @settings.current['video_formats']['bluray_uhd']
    assert_equal ['nvenc', 17, 3], @settings.current.values_at('video2d_encoder', 'video2d_cq', 'max_copy_jobs')
  end

  def test_old_job_limits_migrate_on_disk_and_in_backups
    raw = export.fetch('settings').except('max_encode_jobs').merge(
      'max_2d_jobs' => 3, 'max_3d_jobs' => 2, 'max_copy_jobs' => 6, 'max_makemkv_jobs' => 4
    )
    File.write(@settings.path, JSON.generate(raw))
    @settings.reload
    assert_equal [2, 4], @settings.current.values_at('max_encode_jobs', 'max_copy_jobs')
    refute JSON.parse(File.read(@settings.path)).key?('max_3d_jobs')
    restore(export.merge('settings' => raw.merge('max_2d_jobs' => 1, 'max_copy_jobs' => 3)))
    assert_equal [1, 3], @settings.current.values_at('max_encode_jobs', 'max_copy_jobs')
    assert_raises(Problem) { restore(export.merge('settings' => raw.merge('max_makemkv_jobs' => 11))) }
  end

  def test_iso_preferences_round_trip_and_old_backups_preserve_new_preferences
    @station.configure({ 'iso_reader' => 'dd', 'iso_min_percent' => 98.75 })
    doc = export
    @station.configure({ 'iso_reader' => 'windows', 'iso_min_percent' => 95 })
    restore(doc)
    assert_equal ['dd', 98.75], @settings.current.values_at('iso_reader', 'iso_min_percent')
    doc['settings'] = doc['settings'].except('iso_reader', 'iso_min_percent', 'uhd_stage_playlist')
    restore(doc)
    assert_equal ['dd', 98.75], @settings.current.values_at('iso_reader', 'iso_min_percent')
  end

  def test_settings_only_preview_restore_and_one_time_token
    @station.configure({ 'name' => 'Station 1', 'paths' => { 'dvd' => 'D:\Kino' } })
    @journal.finish(job('failed'))
    doc = export
    assert_equal DEFAULTS.keys.sort, doc['settings'].keys.sort
    refute doc.key?('logs')
    refute doc.key?('history')
    @station.configure({ 'name' => 'Station 2' })
    refute File.exist?(@recovery)
    review = @station.preview_backup(doc, local: true)
    assert_equal 'Station 1', review.dig(:after, :settings, 'name')
    assert_equal 'Station 2', review.dig(:before, :settings, 'name')
    assert_equal 'Station 2', Settings.new(@dir).current['name']
    @journal.log('unrelated event')
    assert_raises(Problem) { @station.restore_backup(review[:token], local: false) }
    @station.restore_backup(review[:token], local: true)
    assert_equal doc['settings'], Settings.new(@dir).current
    assert_equal 'unrelated event', @journal.recent.first[:message]
    assert_equal 1, @journal.counts['failed']
    before = JSON.parse(File.read(@recovery))
    assert_equal 'Station 2', before['settings']['name']
    refute before.key?('logs')
    refute before.key?('history')
    assert_raises(Problem) { @station.restore_backup(review[:token], local: true) }
  end

  def test_3d_encoder_backup_and_pre_hardware_defaults
    @settings.save('bd3d_encoder' => 'qsv', 'bd3d_preset' => 'speed', 'bd3d_quality' => 'custom', 'bd3d_icq' => 14,
                   'bd3d_qsv_compat' => true, 'bd3d_half_suffix' => '.my.HSBS', 'bd3d_suffix' => '.custom.SBS')
    doc = export
    @settings.save({})
    restore(doc)
    assert_equal %w[qsv speed], @settings.current.values_at('bd3d_encoder', 'bd3d_preset')
    assert_equal 14, BD3D.level(@settings.current)
    assert @settings.current['bd3d_qsv_compat']
    assert_equal '.custom.SBS', @settings.current['bd3d_suffix']
    assert_equal '.my.HSBS', @settings.current['bd3d_half_suffix']
    doc['settings'].delete('bd3d_half_suffix')
    doc['settings'].delete('bd3d_suffix')
    doc['settings'].delete('bd3d_qsv_compat')
    restore(doc)
    assert_equal '.3D.SBS', @settings.current['bd3d_suffix']
    assert_equal '.3D.HSBS', @settings.current['bd3d_half_suffix']
    refute @settings.current['bd3d_qsv_compat']
    doc['settings'].delete('bd3d_icq')
    assert_raises(Problem) { BackupFormat.validate(doc, @settings) }
    doc['settings'] = doc['settings'].except(*BD3D::OPTIONS.keys)
    restore(doc)
    assert_equal 'cpu', @settings.current['bd3d_encoder']
    assert_equal 18, BD3D.level(@settings.current)
  end

  def test_partial_3d_success_and_memory_limit_survive_restore
    @settings.save('bd3d_memory_gb' => 13)
    @journal.finish(job('completed').merge(kind: 'bluray_3d', stereo_warning: true))
    doc = export(history: true)
    @settings.save({})
    restore(doc)
    assert_equal 13, @settings.current['bd3d_memory_gb']
    assert @journal.jobs.first[:stereo_warning]
    assert_equal 1, @journal.counts['completed']
    doc['settings'].delete('bd3d_memory_gb')
    restore(doc)
    assert_equal 13, @settings.current['bd3d_memory_gb']
    doc['history'].first['stereo_warning'] = 'yes'
    assert_raises(Problem) { BackupFormat.validate(doc, @settings) }
  end

  def test_video_read_errors_survive_history_restore
    @journal.finish(job('completed').merge(kind: 'bluray_video', stereo_warning: true, video_errors: true,
                                           video_incomplete: true, message: 'Saved as .incomplete.mkv'))
    doc = export(history: true)
    restore(doc)
    assert @journal.jobs.first[:video_errors]
    assert @journal.jobs.first[:video_incomplete]
    assert_equal 'Saved as .incomplete.mkv', @journal.jobs.first[:message]
    doc['history'].first['video_errors'] = 'yes'
    assert_raises(Problem) { BackupFormat.validate(doc, @settings) }
  end

  def test_legacy_3d_destination_is_preserved
    doc = export
    doc['settings']['video_formats']['bluray_3d'] = 'desktop'
    doc['settings']['paths']['bluray_3d_mkv'] = 'D:\Stereo'
    restore(doc)
    assert_equal 'mkv', @settings.current['video_formats']['bluray_3d']
    assert_equal 'D:\Stereo', @settings.current['paths']['bluray_3d_mkv']
  end

  def test_process_settings_after_version_restart
    @settings.save('monitored_processes' => ['Player.exe'])
    doc = export
    assert_equal ['RipStation', VERSION], doc.values_at('format', 'version')
    @settings.save('monitored_processes' => [])
    doc['settings']['monitored_processes'] = ['Player.exe']
    [VERSION, '3.5.2', '3.5.3'].each do |version|
      doc['version'] = version
      assert_equal [ProcessConfig.entry('Player.exe', enabled: false)], BackupFormat.validate(doc, @settings)['settings']['monitored_processes']
      incomplete = doc.merge('settings' => doc['settings'].except('monitored_processes'))
      assert_raises(Problem) { BackupFormat.validate(incomplete, @settings) }
    end
  end

  def test_legacy_backups_before_3_5_2_preserve_monitored_processes
    File.write(@settings.path, JSON.generate('name' => 'Old', 'diagnostics' => 'Off', 'log_path' => 'D:\\old.log'))
    @settings.reload
    assert_equal 'Old', @settings.current['name']
    refute JSON.parse(File.read(@settings.path)).keys.intersect?(Settings::RETIRED_FIELDS)
    @settings.save('monitored_processes' => ['Player.exe'])
    doc = export(history: false, logs: false)
    assert_equal [ProcessConfig.entry('Player.exe', enabled: false)], doc['settings'].delete('monitored_processes')
    assert_raises(Problem) { BackupFormat.validate(doc, @settings) }
    doc['settings'].merge!('diagnostics' => 'Off', 'log_path' => '')
    %w[3.3.0 3.4.0 3.4.2 3.5.0 3.5.1].each do |version|
      doc['version'] = version
      assert_equal [ProcessConfig.entry('Player.exe', enabled: false)], BackupFormat.validate(doc, @settings)['settings']['monitored_processes']
    end
  end

  def test_full_export_includes_archived_rows_and_restores_counts
    501.times { @journal.finish(job('completed')) }
    @journal.finish(job('failed').merge(display_title: 'Titel (2024)'))
    502.times { |i| @journal.log("record #{i}") }
    File.write(@launcher, 'launcher')
    doc = export(history: true, logs: true)
    assert_equal 502, doc['history'].size
    assert_equal 503, doc.dig('logs', 'events').size
    assert_equal 500, @journal.jobs.size
    @station.delete_records('history', 'all')
    assert_empty @journal.counts
    assert_equal 500, @journal.recent.size
    @station.delete_records('logs', 'all')
    refute File.exist?(@launcher)
    assert_empty @journal.recent
    @journal.finish(job('cancelled'))
    @journal.log('second log')
    restore(doc)
    assert_equal 'launcher', File.read(@launcher)
    assert_equal 'record 501', @journal.recent.first[:message]
    assert_equal 'Titel (2024)', @journal.jobs.first[:display_title]
    assert_equal({ 'completed' => 501, 'failed' => 1 }, @journal.counts)
    assert_equal @journal.counts, Journal.new(@dir, @settings).counts
    previous = JSON.parse(File.read(@recovery))
    assert_equal ['cancelled'], previous['history'].map { |j| j['state'] }
    assert_equal ['second log'], previous.dig('logs', 'events').map { |j| j['message'] }
    restore(previous)
    assert_equal({ 'cancelled' => 1 }, @journal.counts)
    refute File.exist?(@launcher)
  end

  def test_login_retention_damage_and_deletion_are_separate_from_backup_and_history
    now = Time.now
    row = { ip: '192.0.2.12', success: false, setup: false }
    login_file = ->(time) { File.join(@journal.folder, "login-#{time.strftime('%F')}.jsonl") }
    [now - 31 * 86_400, now - 2 * 86_400, now].each do |time|
      File.write(login_file.call(time), JSON.generate(row.merge(time: time.iso8601)) + "\n")
    end
    File.open(login_file.call(now), 'a') do |out|
      out.puts JSON.generate(row.merge(time: now.iso8601, ip: '192.0.2.0/24'))
      out.puts JSON.generate(row.merge(time: now.iso8601, password: 'invalid field'))
      out.puts '{"truncated"'
    end
    reloaded = Journal.new(@dir, @settings)
    assert_equal 2, reloaded.logins.size
    assert_equal 2, reloaded.login_files.size
    @journal.reload
    backup = export(logs: true)
    refute_includes backup.to_json, row[:ip]
    restore(backup)
    assert_equal 2, @journal.logins.size
    @station.delete_records('logs', 'older_24h')
    assert_equal [now.iso8601], @journal.logins.map { |r| r[:time] }
    @station.delete_records('history', 'all')
    assert_equal 1, @journal.logins.size
    @station.delete_records('logs', 'all')
    assert_empty @journal.login_files
    assert_empty @journal.logins
  end

  def test_login_log_limits_only_the_dashboard_to_the_latest_500
    501.times do |index|
      @journal.record_login("2001:db8::#{(index + 1).to_s(16)}", success: true, setup: false)
    end
    assert_equal 501, @journal.login_files.sum { |path| File.foreach(path).count }
    recent = @journal.logins
    assert_equal 500, recent.size
    assert_equal '2001:db8::1f5', recent.first[:ip]
    assert_equal '2001:db8::2', recent.last[:ip]
    assert_equal recent, Journal.new(@dir, @settings).logins
  end

  def test_precise_cutoff_and_runtime_logs
    now = Time.now.round
    old, boundary = now - 86_401, now - 86_400
    @journal.finish(job('failed', old))
    @journal.finish(job('completed', boundary))
    events = [old, boundary].map { |t| JSON.generate(time: t.iso8601, message: t.to_s, drive: nil, level: 'info') }
    File.write(@journal.daily_files.first, events.join("\n") + "\n")
    File.write(@launcher, "\uFEFF#{old.iso8601} first\ncontinuation\n#{boundary.iso8601} second\n")
    stdout = File.join(@journal.folder, 'stdout.log')
    File.write(stdout, 'legacy output')
    File.utime(old, old, stdout)
    other = File.join(@journal.folder, 'unrelated.log')
    File.write(other, 'keep')
    %w[history logs].each do |section|
      batch = FileBatch.new
      RecordFiles.new(@journal).purge(batch, section, 'older_24h', now: now)
      batch.commit { @journal.reload }
    end
    assert_equal({ 'completed' => 1 }, @journal.counts)
    assert_equal [boundary.iso8601], @journal.recent.map { |r| r[:time] }
    assert_equal "#{boundary.iso8601} second\n", File.read(@launcher)
    refute File.exist?(stdout)
    writer = RuntimeLog.new(stdout, $stderr)
    writer << "first\n"
    @station.delete_records('logs', 'all')
    refute File.exist?(stdout)
    writer << "again\n"
    assert_includes File.read(stdout), 'again'
    assert_equal 'keep', File.read(other)
    assert_equal 1, @journal.counts['completed']
  end

  def test_streaming_a_large_job_log_and_reading_its_tail
    @web = Web.new(@station, port: 0, home: @dir)
    @thread = Thread.new { @web.start }
    http = AdminClient.setup(@web)
    id = "D-#{'f' * 24}"
    text = "FFmpeg progress\n" * 24_000
    File.binwrite(File.join(@journal.folder, "job-#{id}.txt"), text)
    url = "/api/job-logs/#{id}.txt"
    response = http.get(url)
    assert_equal '200', response.code
    assert_equal text, response.body
    assert_includes response['content-disposition'], "#{id}.txt"
    assert_equal text.byteslice(-192 * 1024, 192 * 1024), http.get("#{url}?tail=1").body
  end

  def test_recent_drive_rips_include_older_history_and_exclude_virtual_sources
    id = "X-#{'d' * 24}"
    JobLog.new(@journal.folder, id).write('First disc')
    @journal.finish(job('completed').merge(drive: 'X', log_id: id))
    11.times do |index|
      @journal.finish(job('failed').merge(label: "Disc #{index}", log_id: "Y-#{'%024x' % index}", drive_rip: true))
    end
    @journal.finish(job('failed').merge(drive: 'X', log_id: "X-#{'a' * 24}", drive_rip: false))
    @journal.finish(job('failed').merge(drive: 'Folder1', log_id: "Folder1-#{'a' * 24}"))
    assert_equal (1..10).to_a.reverse.map { |i| "Disc #{i}" }, @journal.drive_rips.map { |rip| rip[:label] }
    assert_equal [id], @journal.drive_rips(letters: ['X']).map { |rip| rip[:log_id] }
    assert_empty @journal.drive_rips(letters: ['Z'])
  end

  def test_job_and_drive_text_downloads_and_retention
    @web = Web.new(@station, port: 0, home: @dir)
    @thread = Thread.new { @web.start }
    http = AdminClient.setup(@web)
    id = "Y-#{'a' * 24}"
    JobLog.new(@journal.folder, id).write('First title', 'FFmpeg')
    JobLog.new(@journal.folder, "Y-#{'b' * 24}").write('Second title')
    JobLog.new(@journal.folder, "X-#{'c' * 24}").write('Other drive')
    @journal.finish(job('failed').merge(log_id: id, drive_rip: true))
    url = '/api/job-logs/'
    assert_equal %w[X Y], JSON.parse(http.get('/api/job-logs').body)
    individual = http.get("#{url}#{id}.txt")
    assert_equal '200', individual.code
    assert_includes individual.body, '[FFmpeg] First title'
    refute_includes individual.body, 'Second title'
    drive = http.get("#{url}Y.txt")
    assert_equal 'text/plain', drive.content_type
    assert_includes drive.body, 'First title'
    assert_includes drive.body, 'Second title'
    refute_includes drive.body, 'Other drive'
    assert_equal drive.body, http.get("#{url}Y.txt?tail=1").body
    assert_equal '404', http.get("#{url}launcher.log").code
    assert_equal '404', http.get("#{url}Z.txt").code
    doc = export(history: true, logs: true)
    assert_equal id, doc['history'][0]['log_id']
    @station.delete_records('logs', 'all')
    assert_empty JobLog.names(@journal.folder)
    assert_nil @journal.drive_rips.first[:log_id]
    restore(doc)
    assert_equal id, @journal.drive_rips.first[:log_id]
    assert_equal 3, JobLog.names(@journal.folder).size
    assert_equal individual.body, http.get("#{url}#{id}.txt").body
    file = JobLog.paths(@journal.folder, id).first
    File.write(file, "#{(Time.now - 90_000).iso8601} Old\n#{Time.now.iso8601} Recent\n")
    @station.delete_records('logs', 'older_24h')
    assert_includes File.read(file), 'Recent'
    refute_includes File.read(file), 'Old'
    assert_raises(ArgumentError) { JobLog.new(@journal.folder, '../config/admin') }
  end

  def test_rejects_malformed_untrusted_or_changed_data
    @journal.finish(job('completed'))
    [
      ->(x) { x['schema'] = 999 },
      ->(x) { x['settings'].delete('name') },
      ->(x) { x['settings']['movie_naming'] = 'unrecognized' },
      ->(x) { x['settings']['paths']['dvd'] = 'D:\{MISSING}' },
      ->(x) { x['history'][0]['job_id'] = 'a' * 24 },
      ->(x) { x['history'][0]['log_id'] = "Z-#{'a' * 24}" },
      ->(x) { x['history'][0]['drive_rip'] = 'true' },
      ->(x) { x['history'][0]['state'] = 'running' },
      ->(x) { x['logs']['events'][0]['time'] = '2026-02-31T12:21:00Z' },
      ->(x) { x['logs']['files']['../config/settings.json'] = {} }
    ].each do |mutate|
      doc = export(history: true, logs: true)
      mutate.call(doc)
      assert_raises(Problem) { @station.preview_backup(doc, local: true) }
    end
    preview = @station.preview_backup(export(logs: true), local: true)
    @journal.log('changed')
    assert_raises(Problem) { @station.restore_backup(preview[:token], local: true) }
    assert_raises(Problem) { @station.delete_records('logs', 'yesterday') }
    refute File.exist?(@recovery)
  end

  def test_restore_failure_rolls_back_disk_and_memory
    @settings.save('name' => 'Original')
    @journal.finish(job('failed'))
    doc = export(history: true, logs: true)
    doc['settings']['name'] = 'Replacement'
    doc['history'].clear
    doc['logs']['events'].clear
    attempts = 0
    @settings.define_singleton_method(:reload) do
      super()
      attempts += 1
      raise IOError, 'Injected restore failure' if attempts == 1
    end
    assert_raises(IOError) { restore(doc) }
    assert_equal 'Original', @settings.current['name']
    assert_equal 'Original', Settings.new(@dir).current['name']
    assert_equal 'Station started', @journal.recent.first[:message]
    assert_equal 1, @journal.counts['failed']
    assert_empty Dir.glob(File.join(@dir, '**', '*.{old,new}'))
  end

  def test_http_proxy_preview_confirmation_and_local_token
    @web = Web.new(@station, port: 0, home: @dir)
    @thread = Thread.new { @web.start }
    http = AdminClient.setup(@web)
    headers = { 'Content-Type' => 'application/json', 'X-RipStation' => '1' }
    proxy = headers.merge('X-Forwarded-For' => '192.168.10.22')
    secret = 'example.token.for.use.in.tests.only'
    token = JSON.generate(token: secret)
    assert_equal '422', http.post('/api/tmdb', token, proxy).code
    assert_equal '200', http.post('/api/tmdb', token, headers).code
    assert @station.tmdb_configured?
    refute_includes http.get('/api/settings').body, secret
    response = http.post('/api/backup/export', JSON.generate(history: false, logs: true), proxy)
    assert_equal '200', response.code
    assert_includes response['Content-Disposition'], 'attachment'
    refute_includes response.body, secret
    doc = JSON.parse(response.body)
    doc['settings'].merge!('power' => true, 'movie_naming' => 'tmdb', 'name' => 'Kino Zürich',
                           'login_whitelist' => '192.0.2.1', 'trusted_proxies' => '192.0.2.12')
    doc['logs']['files']['startup.log'] = { 'text' => 'Z' * 40_000, 'modified_at' => Time.now.iso8601 }
    response = http.post('/api/backup/preview', "\uFEFF" + JSON.generate(doc), proxy)
    assert_equal '200', response.code, response.body
    review = JSON.parse(response.body)
    assert_equal %w[movie_naming power trusted_proxies], review['kept'].sort
    assert_equal 'RipStation', @settings.current['name']
    assert_equal '422', http.post('/api/backup/import', JSON.generate(token: review['token']), proxy).code
    request = JSON.generate(token: review['token'], confirm: true)
    assert_equal '200', http.post('/api/backup/import', request, proxy).code
    assert_equal 'Kino Zürich', @settings.current['name']
    assert_equal '192.0.2.1', @settings.current['login_whitelist']
    assert_empty @settings.current['trusted_proxies']
    refute @settings.current['power']
    assert_equal DEFAULTS['movie_naming'], @settings.current['movie_naming']
    assert @station.tmdb_configured?
    refute_includes File.read(@recovery), secret
    assert_equal '422', http.post('/api/records/delete', '{"section":"logs","scope":"all"}', proxy).code
    assert_equal '200', http.post('/api/records/delete', '{"section":"logs","scope":"all","confirm":true}', proxy).code
    assert_empty @journal.recent
    assert_equal '200', http.post('/api/tmdb', '{"token":null}', headers).code
    refute @station.tmdb_configured?
  end
end
