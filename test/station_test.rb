# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require 'stringio'
require_relative '../app/web'
require_relative 'admin_client'
require_relative 'startup_scripts_fixture'

class StationTest < Minitest::Test
  include RipStation

  def setup
    @dir = Dir.mktmpdir('rip test ')
    @disc = { letter: 'X', label: 'Film & Archive', kind: 'dvd', source: File.join(@dir, 'disc'), size: 2048 * 537, id: 1 }
    @tools = { dd: ENV.fetch('DD', 'dd'), ffmpeg: ENV.fetch('FFMPEG', 'ffmpeg'), ffprobe: ENV.fetch('FFPROBE', 'ffprobe') }
    @cfg = DEFAULTS.merge('paths' => DESTINATIONS.to_h { |kind| [kind, @dir] }, 'audio_metadata' => false,
                          'iso_reader' => 'dd')
    @target = File.join(@dir, @disc[:label] + '.iso')
    @log = []
    @updates = []
  end

  def teardown
    @web&.shutdown
    @thread&.join
    @station&.stop
    FileUtils.remove_entry(@dir)
  end

  def task(cancel = -> { false })
    Task.new(@tools, @disc, @cfg, cancel, ->(msg) { @log << msg }) { |attrs| @updates << attrs }
  end

  def test_job_log_keeps_ffmpeg_details_and_returns_only_progress_to_the_task
    log = JobLog.new(@dir, "X-#{'a' * 24}")
    worker = Task.new(@tools, @disc, @cfg, -> { false }, ->(msg) { @log << msg }, job_log: log)
    binary = "[info] Größe\r\n".b
    assert_empty log.feed(binary.byteslice(0, 10))
    assert_empty log.feed(binary.byteslice(10..))
    cmd = [@tools[:ffmpeg], '-v', 'error', '-nostdin', '-xerror', '-progress', 'pipe:1',
           '-f', 'lavfi', '-i', 'color=size=64x64:duration=0.15', '-f', 'null', '-']
    output = worker.execute(cmd, @dir, quiet: true, &:bytesize)
    assert_includes output, 'progress=end'
    refute_includes output, '[info]'
    assert_empty @log
    assert_raises(Problem) do
      worker.execute([@tools[:ffmpeg], '-v', 'error', '-xerror', '-i', 'missing.wav', '-f', 'null', '-'],
                     @dir, quiet: true, &:bytesize)
    end
    paths = JobLog.paths(@dir, 'X')
    assert_equal 1, paths.size
    text = JobLog.tail(paths)
    assert_includes text, '[FFmpeg] [info] Größe'
    assert_includes text, 'Input #0'
    assert_includes text, 'out_time='
    assert_includes text, 'FFmpeg exit 0'
    assert_includes text, 'missing.wav'
    assert_equal 2, text.scan('Starting FFmpeg').size
  end

  def executable(text)
    path = File.join(@dir, 'mock tool')
    File.write(path, "#!#{RbConfig.ruby}\n#{text}")
    File.chmod(0o755, path)
    path
  end

  def wait_for(seconds = 8)
    Timeout.timeout(seconds) { sleep 0.02 until yield }
  end

  def test_settings_validate_and_reload
    s = Settings.new(@dir)
    assert_equal 'wav', s.current['format']
    assert_empty s.current['drives']
    assert_raises(Problem) { s.save('drives' => ['X', 'X']) }
    assert_raises(Problem) { s.save('drives' => ['Y:']) }
    assert_raises(Problem) { s.save('port' => 80) }
    assert_raises(Problem) { s.save('log_path' => '\\\\host\share\file.log') }
    assert_raises(Problem) { s.save('paths' => { 'dvd' => '\\\\nas\share\..\here' }) }
    assert_raises(Problem) { s.save('paths' => { 'dvd' => '\\\\.\X:' }) }
    s.save('drives' => ['X'], 'paths' => { 'dvd' => '\\\\nas\Video\{LABEL}' })
    assert_equal s.current, Settings.new(@dir).current
    assert_equal '\\\\nas\Video\Film & Archive', Targets.directory(s.current, @disc)
    assert_equal '_CON', Targets.clean('CON')
    assert_equal 'A__B_C', Targets.clean('A\/B:C.')
  end

  def test_authenticated_system_console_is_limited_to_this_start
    @station = Station.new(@dir, Demo.new, {}, autostart: false)
    console = RuntimeLog::Console.new
    log = File.join(@station.journal.folder, 'stdout.log')
    File.write(log, "previous session\n")
    output = RuntimeLog.new(log, $stdout, console: console)
    terminal = StringIO.new
    errors = RuntimeLog.new(nil, terminal, console: console, channel: 'stderr')
    output << "first\nsecond\n"
    errors.write("Error <text> · Ü\n")
    assert_equal "Error <text> · Ü\n", terminal.string
    assert_includes File.read(log), 'first'
    @web = Web.new(@station, port: 0, home: @dir, console: console)
    @thread = Thread.new { @web.start }
    http = AdminClient.setup(@web)
    response = http.get('/api/system', 'X-Forwarded-For' => '192.168.1.1')
    assert_equal '200', response.code
    assert_equal 'no-store', response['cache-control']
    data = JSON.parse(response.body)
    assert_equal [VERSION, RELEASE_STAGE, RUBY_VERSION, RUBY_PLATFORM, RbConfig.ruby, Puma::Const::PUMA_VERSION],
                 data.values_at('version', 'stage', 'ruby', 'platform', 'executable', 'puma')
    assert_match(/\A\d+\.\d+\.\d+\z/, data['installer_ruby'])
    lines = data.dig('console', 'text').lines
    assert_equal 3, lines.size
    assert_includes lines.first, '[stdout] first'
    assert_includes lines.last, '[stderr] Error <text> · Ü'
    cursor = data.dig('console', 'cursor')
    path = "/api/system?since=#{URI.encode_www_form_component(cursor)}"
    refute JSON.parse(http.get(path).body).fetch('console').key?('text')
    output << 'new output'
    assert_includes JSON.parse(http.get(path).body).dig('console', 'text'), 'new output'
    headers = { 'X-RipStation' => '1', 'Content-Type' => 'application/json' }
    assert_equal '200', http.post('/api/records/delete', JSON.generate(section:'logs', scope:'all', confirm:true), headers).code
    assert_empty JSON.parse(http.get('/api/system').body).dig('console', 'text')
    assert_empty RuntimeLog::Console.new.snapshot(cursor)[:text]
  end

  def test_console_limit_and_log_deletion
    console = RuntimeLog::Console.new
    console.record(Time.now - 90_000, 'stderr', 'old')
    console.record(Time.now, 'stdout', 'recent')
    console.purge('older_24h')
    assert_equal 1, console.snapshot(nil)[:first]
    assert_match(/\[stdout\] recent\z/, console.snapshot(nil)[:text])
    console.record(Time.now, 'stderr', 'Ü' * RuntimeLog::Console::MAX_BYTES)
    assert_operator console.snapshot(nil)[:text].bytesize, :<=, RuntimeLog::Console::MAX_BYTES
    assert console.snapshot(nil)[:text].valid_encoding?
  end

  def test_windows_edition_and_build
    values = { 'ProductName'=>'Windows 10 Pro', 'CurrentBuildNumber'=>'22631', 'UBR'=>123,
               'DisplayVersion'=>'23H2', 'ReleaseId'=>'2009' }
    assert_equal({ name:'Windows 11 Pro', release:'23H2', build:'22631.123' }, SystemInfo.windows_details(values))
    assert_equal 'Windows 10 Pro', SystemInfo.windows_details(values.merge('CurrentBuildNumber'=>'19045'))[:name]
    assert_equal 'Windows Server 2025', SystemInfo.windows_details(values.merge('ProductName'=>'Windows Server 2025'))[:name]
  end

  def test_tool_versions_cached_until_file_changes
    exe = executable(<<~'RUBY')
      abort unless ARGV == ['-version']
      File.open(__FILE__ + '.runs', 'a') { |f| f << 'a' }
      puts 'ffmpeg version 9.1-essentials_build-www.gyan.dev'
    RUBY
    probe = ToolRepair.new(@dir, { ffmpeg: exe }, nil)
    wait_for { probe.versions.key?(:ffmpeg) }
    assert_equal '9.1-essentials_build-www.gyan.dev', probe.versions[:ffmpeg]
    assert_equal 'a', File.read(exe + '.runs')
    executable("puts 'ffmpeg version 9.2'")
    wait_for { probe.versions[:ffmpeg] == '9.2' }
    File.delete(exe)
    refute probe.versions.key?(:ffmpeg)
    assert_nil ToolVersions.read(:ffmpeg, exe)
    assert_equal '0.13.0', ToolVersions.read(:dd, executable("puts 'dd (uutils coreutils) 0.13.0'"))
    assert_equal '104.0', ToolVersions.read(:mkvmerge, executable("puts 'mkvmerge v104.0 (64-bit)'"))
    assert_nil ToolVersions.read(:ffprobe, executable("puts 'no version'"))
  ensure
    probe&.stop
  end

  def test_startup_scripts_run_once_in_order_and_continue_after_errors
    capture_io { assert StartupScriptsFixture.check(@dir) }
  end

  def test_startup_script_long_stderr_keeps_the_final_trace
    journal = Journal.new(@dir, Settings.new(@dir))
    repair = ToolRepair.new(@dir, {}, journal)
    folder = File.join(@dir, 'scripts', 'after_tools_ready')
    FileUtils.mkdir_p(folder)
    File.write(File.join(folder, 'long.rb'), "warn 'x' * 18000\nraise 'final error'")
    capture_io { repair.send(:run_startup_scripts) }
    trace = journal.recent.first[:message]
    assert_includes trace, 'Earlier output omitted'
    assert_includes trace, 'final error'
    assert_includes trace, 'long.rb:2'
    assert_operator trace.bytesize, :<, 17 * 1024
  end

  def test_startup_scripts_require_successful_tool_startup
    journal = Journal.new(@dir, Settings.new(@dir))
    repair = ToolRepair.new(@dir, {}, journal)
    def repair.after_tools_ready = raise('Hook failed')
    repair.send(:finish_startup, [])
    folder = File.join(@dir, 'scripts', 'after_tools_ready')
    refute Dir.exist?(folder)
    assert_empty journal.recent
    def repair.installed?(_key) = true
    repair.send(:finish_startup, [])
    assert_match(/Hook failed/, journal.recent.first[:message])
    refute Dir.exist?(folder)
    def repair.after_tools_ready = nil
    repair.send(:finish_startup, [])
    assert_empty Dir.children(folder)
  ensure
    repair&.stop
  end

  def test_startup_scripts_forward_console_output_and_stop_on_shutdown
    repair = ToolRepair.new(@dir, {}, nil)
    def repair.after_tools_ready = nil
    def repair.installed?(_key) = true
    def repair.scan_encoders = nil
    folder = File.join(@dir, 'scripts', 'after_tools_ready')
    FileUtils.mkdir_p(folder)
    File.write(File.join(folder, 'first.rb'), <<~'RUBY')
      $stdout.sync = true
      puts 'standard output'
      warn 'standard error'
      File.write('started', '')
      sleep 30
    RUBY
    File.write(File.join(folder, 'second.rb'), "File.write('unexpected', '')")
    output, errors = capture_io do
      repair.start
      wait_for { File.exist?(File.join(@dir, 'started')) }
      Timeout.timeout(5) { repair.stop }
    end
    assert_includes output, 'standard output'
    assert_includes errors, 'standard error'
    refute File.exist?(File.join(@dir, 'unexpected'))
  ensure
    repair&.stop
  end

  def test_startup_script_launch_exception_includes_backtrace_and_continues
    journal = Journal.new(@dir, Settings.new(@dir))
    repair = ToolRepair.new(@dir, {}, journal)
    folder = File.join(@dir, 'scripts', 'after_tools_ready')
    FileUtils.mkdir_p(folder)
    File.write(File.join(folder, 'first.rb'), '')
    File.write(File.join(folder, 'next.rb'), "File.write('continued', 'yes')")
    def repair.run_startup_script(path)
      raise Errno::EACCES, 'launch denied' if File.basename(path) == 'first.rb'
      super
    end
    repair.send(:run_startup_scripts)
    error = journal.recent.find { |event| event[:level] == 'error' }.fetch(:message)
    assert_includes error, 'first.rb · execution error'
    assert_includes error, 'launch denied'
    assert_match(/station_test\.rb:\d+/, error)
    assert_equal 'yes', File.read(File.join(@dir, 'continued'))
  end

  def test_encoder_matrix_checks_real_frames_and_keeps_failures_separate
    exe = executable(<<~'RUBY')
      exit if ARGV.include?('-version')
      abort 'Expected a short synthetic source' unless ARGV.include?('lavfi') && ARGV.include?('-frames:v')
      codec = ARGV.fetch(ARGV.index('-c:v') + 1)
      abort 'Driver missing' if codec.end_with?('_amf')
      abort 'Too wide' if codec == 'hevc_qsv' && ARGV.any? { |s| s.include?('3840x1080') }
    RUBY
    repair = ToolRepair.new(@dir, TOOLS.transform_values { exe }, nil)
    def repair.after_tools_ready = nil
    repair.start
    wait_for { repair.encoder_results.values.sum(&:size) == 16 }
    results = repair.encoder_results
    assert_equal [true], results.fetch('CPU').values.uniq
    assert_equal [true], results.fetch('NVIDIA NVENC').values.uniq
    assert_equal ['Driver missing'], results.fetch('AMD AMF').values.uniq
    assert_equal 'Too wide', results.dig('Intel QSV', 'h265_full')
    assert_equal true, results.dig('Intel QSV', 'h265_half')
    assert_equal true, results.dig('Intel QSV', 'h264_full')
  ensure
    repair&.stop
  end

  def test_station_cpu_and_physical_memory_usage
    gib = 2**30
    base = 2**48
    source = Struct.new(:cpu_times, :physical_memory).new([base, base, base], [32 * gib, 12 * gib])
    monitor = SystemUsage.new(source)
    assert_equal({ cpu_percent: nil, ram_percent: 63, ram_used: 20 * gib, ram_total: 32 * gib }, monitor.sample)

    # Kernel time includes idle. With 80 kernel and 20 user ticks, 60 idle leaves 40% busy.
    source.cpu_times = [base + 60, base + 80, base + 20]
    assert_equal 40, monitor.sample[:cpu_percent]
    assert_nil monitor.sample[:cpu_percent]
    source.cpu_times = [base + 160, base + 180, base + 20]
    source.physical_memory = nil
    assert_equal({ cpu_percent: 0, ram_percent: nil }, monitor.sample)
    source.cpu_times = [base + 160, base + 200, base + 100]
    source.physical_memory = [gib, 0]
    assert_equal [100, 100], monitor.sample.values_at(:cpu_percent, :ram_percent)

    # A missing reading resets the CPU baseline without hiding valid memory.
    source.cpu_times = nil
    source.physical_memory = [gib, gib]
    assert_equal [nil, 0], monitor.sample.values_at(:cpu_percent, :ram_percent)
    source.cpu_times = [20, 40, 20]
    source.physical_memory = [0, 0]
    assert_equal({ cpu_percent: nil, ram_percent: nil }, monitor.sample)
    source.cpu_times = [10, 30, 0]
    assert_nil monitor.sample[:cpu_percent]
    source.cpu_times = [20, 45, 5]
    assert_equal 50, monitor.sample[:cpu_percent]
  end

  def test_gpu_meters_track_adapters_and_the_busiest_engine
    source = Struct.new(:cpu_times, :physical_memory).new(nil, [8, 4])
    gpu = Struct.new(:adapters, :engines).new({ 0x10000000a => 'Intel', 0x20 => 'Other GPU' }, nil)
    monitor = SystemUsage.new(source, gpu: gpu)
    assert_equal [nil, nil], monitor.sample[:gpus].map { |g| g[:percent] }
    gpu.engines = [
      ['pid_42_luid_0x00000001_0x0000000a_phys_0_eng_0_engtype_3D', 20.1],
      ['pid_42_luid_0x00000001_0x0000000a_phys_0_eng_1_engtype_VideoEncode', 60.2],
      ['pid_44_luid_0x00000001_0x0000000a_phys_0_eng_1_engtype_VideoEncode', 13.4],
      ['pid_44_luid_0x00000000_0x00000020_phys_0_eng_0_engtype_3D', 101.5],
      ['pid_45_luid_0x00000000_0x00000020_phys_0_eng_1_engtype_3D', Float::NAN],
      ['_Total', 100.0]
    ]
    assert_equal [{name:'Intel',percent:74},{name:'Other GPU',percent:100}], monitor.sample[:gpus]
    gpu.engines = [['pid_1_luid_0x0_0x20_phys_0_eng_0_engtype_3D', 0]]
    assert_equal [nil, 0], monitor.sample[:gpus].map { |g| g[:percent] }
    gpu.define_singleton_method(:engines) { raise 'Driver unavailable' }
    assert_equal 50, monitor.sample[:ram_percent]
    assert_equal [nil, nil], monitor.sample[:gpus].map { |g| g[:percent] }
  end

  def test_remote_display_and_counter_indices_do_not_create_extra_gpus
    source = Struct.new(:cpu_times, :physical_memory).new(nil, [8, 4])
    model = 'Intel(R) UHD Graphics 630'
    adapters = { 1 => model, 2 => 'Microsoft Remote Display Adapter', 3 => 'Microsoft Basic Render Driver' }
    gpu = Struct.new(:adapters, :engines).new(adapters, nil)
    monitor = SystemUsage.new(source, gpu: gpu)
    assert_equal [{ name: model, percent: nil }], monitor.sample[:gpus]
    gpu.engines = [
      ['pid_12_luid_0x0_0x1_phys_1_eng_0_engtype_3D', 0],
      ['pid_12_luid_0x0_0x2_phys_0_eng_0_engtype_3D', 42],
      ['pid_12_luid_0x0_0x4_phys_0_eng_0_engtype_3D', 60]
    ]
    assert_equal [{ name: model, percent: 0 }], monitor.sample[:gpus]
    gpu.engines[0][1] = 25
    gpu.engines << ['pid_12_luid_0x0_0x1_phys_0_eng_0_engtype_3D', 39]
    assert_equal [{ name: model, percent: 39 }], monitor.sample[:gpus]
    # Two distinct adapters of the same model must stay separate, even when idle.
    gpu.adapters = { 1 => model, 5 => model }
    assert_equal [{ name: model, percent: 39 }, { name: model, percent: nil }], monitor.sample[:gpus]
    gpu.adapters = {}
    assert_empty monitor.sample[:gpus]
    gpu.adapters = nil
    assert_equal [39, 42, 60], monitor.sample[:gpus].map { |g| g[:percent] }
  end

  def test_migrate_distinct_legacy_executable_names
    settings = Settings.new(@dir)
    assert_empty settings.current['monitored_processes']
    File.write(settings.path, JSON.generate('monitored_processes' => ['Player.exe', 'Encoder Tool.exe', 'PLAYER.EXE', 'Other.exe']))
    settings = Settings.new(@dir) { ['C:\Apps\PLAYER.EXE', 'D:\A\Encoder Tool.exe', 'D:\B\Encoder Tool.exe'] }
    assert_equal [ProcessConfig.entry('C:\Apps\PLAYER.EXE'), ProcessConfig.entry('Encoder Tool.exe', enabled: false),
                  ProcessConfig.entry('Other.exe', enabled: false)], settings.current['monitored_processes']
    assert_equal settings.current, Settings.new(@dir) { raise 'Must migrate only once' }.current
    [nil, 23, '', 'empty', '.exe', 'C:\foo.exe', 'test/foo', "test\n.exe", 'bad*'].each do |bad|
      assert_raises(Problem) { settings.validate('monitored_processes' => [bad]) }
    end
    assert_raises(Problem) { settings.validate('monitored_processes' => ['foo.exe'] * 33) }
  end

  def test_server_repairs_only_missing_packages_logs_failures_and_supports_local_retry
    ready = File.join(@dir, 'installed')
    File.write(ready, 'OK')
    tools = TOOLS.transform_values { ready }.merge(mvc: File.join(@dir, 'missing.dll'),
                                                   ffprobe: File.join(@dir, 'ffprobe.exe'))
    @station = Station.new(@dir, Object.new, tools, autostart: false, repair_tools: true)
    @station.configure(@station.settings.current.merge('monitored_processes' => [ProcessConfig.entry('C:\Tools\Independent.exe')]))
    repairs = @station.tool_repair
    attempts = Queue.new
    resume = Queue.new
    repairs.define_singleton_method(:run_installer) do |key, stage|
      attempts << key
      File.write(File.join(stage, 'incomplete'), 'download')
      if key == :mvc
        resume.pop
        raise Problem, 'SHA-256 mismatch' unless @retry
        File.write(@tools[:mvc], 'verified')
      elsif key == :ffmpeg
        File.write(@tools[:ffprobe], 'verified')
      end
    ensure
      @retry = true if key == :mvc
    end
    @station.start
    wait_for { attempts.size == 2 && repairs.status[:ffprobe] == 'installed' }
    assert_equal %i[ffmpeg mvc], [attempts.pop, attempts.pop].sort
    assert_equal 'repairing', repairs.status[:mvc]
    assert_nil repairs.waiting_for(@disc, @cfg)
    assert_equal 'MVCSource', repairs.waiting_for({ kind: 'bluray_3d' }, @cfg.merge('bd3d_test' => true))
    @station.retry_tool('mvc', local: true)
    assert_empty attempts
    resume << true
    wait_for { repairs.status[:mvc] == 'missing' }
    assert @station.journal.recent.any? { |event| event[:level] == 'error' && event[:message].match?(/MVCSource.*SHA-256/) }
    @web = Web.new(@station, port: 0, home: @dir)
    @thread = Thread.new { @web.start }
    http = AdminClient.setup(@web)
    headers = { 'X-RipStation' => '1', 'Content-Type' => 'application/json' }
    assert_equal '422', http.post('/api/tools/repair', '{"tool":"Independent.exe"}', headers).code
    assert_equal '422', http.post('/api/tools/repair', '{"tool":"mvc","url":"other"}', headers).code
    assert_equal '422', http.post('/api/tools/repair', '{"tool":"mvc"}', headers.merge('X-Real-IP'=>'192.168.1.1')).code
    assert_equal '200', http.post('/api/tools/repair', '{"tool":"mvc"}', headers).code
    resume << true
    wait_for { repairs.status[:mvc] == 'installed' && Dir.empty?(File.join(@dir, 'tmp')) }
    assert_equal :mvc, attempts.pop
    assert_equal 'installed', JSON.parse(http.get('/api/status').body).dig('tool_status','mvc')
    assert_equal 'OK', File.read(ready)
    assert_equal ['C:\Tools\Independent.exe'], JSON.parse(http.get('/api/status').body)['processes'].map { |p| p['path'] }
    @station.configure(@station.settings.current.merge('monitored_processes' => []))
    assert_empty JSON.parse(http.get('/api/status').body)['processes']
    repairs.start
    assert_empty attempts
  ensure
    resume&.close
  end

  def test_startup_keeps_interactive_setups_separate_from_installed_tools
    ready = File.join(@dir, 'installed')
    File.write(ready, 'OK')
    tools = TOOLS.transform_values { ready }.merge(makemkv: File.join(@dir, 'missing.exe'))
    @station = Station.new(@dir, Object.new, tools, autostart: false, repair_tools: true)
    manifest = { makemkv: { url: 'https://example.test/setup.exe', sha256: Digest::SHA256.hexdigest('fixture') } }
    FileUtils.mkdir_p(File.join(@dir, 'install'))
    File.write(File.join(@dir, 'install', 'packages.json'), JSON.generate(manifest))
    @station.tool_repair.define_singleton_method(:run_installer) do |_, _|
      folder = File.join(@home, 'tools', 'setup')
      FileUtils.mkdir_p(folder)
      File.write(File.join(folder, 'setup.exe'), 'fixture')
    end
    @station.start
    wait_for { @station.tool_repair.status[:makemkv] == 'setup' }
    assert_match(/MakeMKV.*tools\\setup\\setup.exe/, @station.journal.recent.first[:message])
    refute File.exist?(tools[:makemkv])
  end

  def test_media_structure
    assert_nil Media.video_kind(@dir)
    Dir.mkdir(File.join(@dir, 'VIDEO_TS'))
    assert_equal 'dvd_video', Media.video_kind(@dir)
    bd = File.join(@dir, 'BDMV')
    FileUtils.mkdir_p(File.join(bd, 'BACKUP'))
    path = File.join(bd, 'index.bdmv')
    index = 'INDX0200'.b + "\0" * 32 + [34].pack('N') + "\0" * 34
    { 0 => 'bluray_video', 0x40 => 'bluray_video', 0x20 => 'bluray_3d', 0x60 => 'bluray_3d' }.each do |flags, kind|
      index.setbyte(44, flags)
      File.binwrite(path, index)
      assert_equal kind, Media.video_kind(@dir)
    end
    backup = File.join(bd, 'BACKUP', 'index.bdmv')
    File.rename(path, backup)
    File.binwrite(path, 'INDX0200')
    assert_equal 'bluray_3d', Media.video_kind(@dir)
    index.setbyte(44, 0)
    File.binwrite(path, index.sub('0200', '0300'))
    assert_equal 'bluray_uhd', Media.video_kind(@dir)
    ssif = File.join(bd, 'STREAM', 'SSIF')
    FileUtils.mkdir_p(ssif)
    File.binwrite(path, index)
    assert_equal 'bluray_video', Media.video_kind(@dir)
    File.binwrite(File.join(ssif, '00042.SSIF'), 'video')
    assert_equal 'bluray_3d', Media.video_kind(@dir)
  end

  def test_video_settings_and_upgrading_paths
    s = Settings.new(@dir)
    s.save('paths' => { 'bluray_video' => 'D:\BD', 'cd' => 'C:\CD' })
    assert_equal 'C:\CD', s.current['paths']['vcd']
    assert_equal 'D:\BD', s.current['paths']['bluray_uhd']
    @disc[:kind] = 'bluray_3d'
    assert_equal 'D:\BD', Targets.directory(s.current, @disc)
    cfg = s.current.merge('video_formats' => { 'bluray_3d' => 'mkv' })
    assert_raises(Problem) { Targets.directory(cfg, @disc) }
    s.save(cfg.merge('paths' => cfg['paths'].merge('bluray_3d_mkv' => '\\\\nas\3D\{LABEL}', 'bluray_uhd' => '')))
    current = Settings.new(@dir).current
    assert_equal '\\\\nas\3D\Film & Archive', Targets.directory(current, @disc)
    assert_equal 'D:\BD', current['paths']['bluray_3d']
    assert_empty current['paths']['bluray_uhd']
    assert_equal 'iso', current['video_formats']['dvd_video']
    assert_raises(Problem) { s.validate('video_formats' => { 'audio' => 'mkv' }) }
    assert_raises(Problem) { s.validate('video_formats' => { 'dvd_video' => 'exe' }) }
    assert_raises(Problem) { s.validate('min_minutes' => -1) }
    assert_raises(Problem) { s.validate('sbs' => 'other') }
  end

  def test_old_3d_settings_become_automatic_and_keep_the_destination
    s = Settings.new(@dir)
    data = { 'video_formats' => { 'bluray_3d' => 'desktop' }, 'bd3d_codec' => 'h265',
             'paths' => { 'bluray_3d_mkv' => 'D:\Stereo' } }
    assert_raises(Problem) { s.validate(data) }
    File.write(s.path, JSON.generate(data))
    cfg = Settings.new(@dir).current
    assert_equal 'mkv', cfg['video_formats']['bluray_3d']
    assert_equal 'h265', cfg['bd3d_codec']
    assert_equal 'D:\Stereo', Targets.directory(cfg, kind: 'bluray_3d', label: 'Film', letter: 'Z')
    assert_equal cfg, JSON.parse(File.read(s.path))
  end

  def test_3d_preview_settings_are_explicit_and_never_launch_a_full_job
    settings = Settings.new(@dir)
    assert_equal 18, BD3D.level(settings.current)
    refute settings.current['bd3d_test']
    assert_equal 10, settings.current['bd3d_test_minutes']
    [0, 1.5, 241].each { |bad| assert_raises(Problem) { settings.validate('bd3d_test_minutes' => bad) } }
    %w[bd3d_test bd3d_test_minutes bd3d_codec bd3d_quality bd3d_crf].each do |key|
      assert_raises(Problem) { settings.validate(key => 'bad') }
    end
    assert_raises(Problem) { settings.validate('bd3d_crf' => 52) }
    assert_raises(Problem) { settings.validate('bd3d_test' => true) }
    @cfg = @cfg.merge('bd3d_test' => true)
    @disc[:kind] = 'bluray_3d'
    assert_raises(Problem) { task.run }
    @cfg = @cfg.merge('video_formats' => { 'bluray_3d' => 'mkv' }, 'bd3d_quality' => 'custom', 'bd3d_crf' => 17)
    assert_equal 17, BD3D.level(@cfg)
    assert Targets.preview?(@cfg, @disc)
    refute Targets.preview?(@cfg, @disc.merge(kind: 'dvd_video'))
    assert_match(/MVCSource missing/, assert_raises(Problem) { task.run }.message)
    refute File.exist?(@target)
  end

  def test_drive_logs_survive_eject_new_disc_and_station_restart
    device = Demo.new
    @station = Station.new(@dir, device, @tools, interval: 0.02, autostart: false)
    def @station.wait_for_drive(_letter, _phase, cancel, _seconds) = !cancel.call
    @station.configure(@station.settings.current.merge('drives' => ['Z'], 'eject_success' => true))
    drive = -> { @station.snapshot[:drives].first }
    device.insert('Z', 'audio', 'First album', 1.0)
    wait_for { drive.call[:state] == 'empty' && @station.journal.jobs.size == 1 }
    first = drive.call.fetch(:last_rip)
    assert_equal 'First album', first[:label]
    assert_equal 'completed', first[:state]
    assert_nil drive.call[:log_id]

    device.insert('Z', 'dvd', 'Second disc')
    wait_for { drive.call[:state] == 'running' }
    second_id = drive.call.fetch(:log_id)
    refute_equal first.fetch(:log_id), second_id
    assert_equal first, drive.call[:last_rip]
    @station.command('cancel', 'Z')
    wait_for { drive.call[:state] == 'cancelled' }
    @station.command('eject', 'Z')
    wait_for { drive.call[:state] == 'empty' }
    assert_equal second_id, drive.call.dig(:last_rip, :log_id)
    assert_empty @station.jobs[:jobs]
    assert_equal %w[cancelled completed], @station.jobs[:drive_rips].map { |rip| rip[:state] }

    @station.stop
    @station = Station.new(@dir, device, @tools, interval: 0.02)
    wait_for { drive.call[:state] == 'empty' }
    assert_equal second_id, drive.call.dig(:last_rip, :log_id)
    assert_equal first, @station.jobs[:drive_rips].last
    text = JobLog.tail(JobLog.paths(@station.journal.folder, first[:log_id]))
    assert_includes text, 'First album'
    refute_includes text, 'Second disc'
    @station.delete_records('logs', 'all')
    assert_nil drive.call.dig(:last_rip, :log_id)
    @station.delete_records('history', 'all')
    assert_nil drive.call[:last_rip]
    assert_empty @station.jobs[:drive_rips]
  end

  def test_mounted_iso_stays_mounted_after_test_and_eject_all
    @station = Station.new(@dir, Demo.new, @tools, interval: 0.02, autostart: false)
    assert_includes @station.mounted_drives, 'V'
    @station.configure(@station.settings.current.merge('drives' => ['V'], 'bd3d_test' => true,
                                                        'video_formats' => { 'bluray_3d' => 'mkv' }))
    wait_for(12) { @station.snapshot[:drives].first[:state] == 'completed' }
    row = @station.snapshot[:drives].first
    assert row[:mounted]
    assert row[:preview]
    assert_empty @station.jobs[:drive_rips]
    assert_equal 10, row[:test_minutes]
    assert_match(/\.TEST\.3D\.HSBS\.mkv$/, row[:path])
    assert_raises(Problem) { @station.command('eject', 'V') }
    @station.command('eject_all')
    sleep 0.1
    assert_equal row, @station.snapshot[:drives].first
    assert_equal 1, @station.journal.jobs.size
  end

  def test_local_and_network_destinations
    settings = Settings.new(@dir)
    paths = { 'cd' => 'C:\data', 'dvd' => 'D:\Meine Filme\{LABEL}', 'audio' => '\\\\nas\Musik',
              'bluray' => 'e:/Archiv/Filme', 'mixed' => 'F:\\' }
    settings.save('paths' => paths)
    saved = Settings.new(@dir).current
    assert_equal 'C:\data', saved['paths']['cd']
    assert_equal 'D:\Meine Filme\Film & Archive', Targets.directory(saved, @disc)
    timed = settings.validate('paths' => { 'dvd' => 'D:\Rips\{YEAR}\{DATE}\{TIME}' })
    active = @disc.merge(job_started_at: Time.local(2025, 6, 1, 23, 59, 59))
    assert_equal 'D:\Rips\2025\2025-06-01\23-59-59', Targets.directory(timed, active)
    assert_equal '\\\\nas\Musik', saved['paths']['audio']
    assert_equal 'e:\Archiv\Filme', saved['paths']['bluray']
    assert_equal 'F:\\', saved['paths']['mixed']
    assert_empty saved['paths']['dvd_video']
    assert_raises(Problem) { Targets.test_write('') }
    ['C:', 'C:relative', 'relative', '\folder', 'C:\..\folder', 'C:/Rips/../folder',
     'C:\Rips:stream', 'D:\Rips\*', '\\\\nas', '\\\\?\C:\temp', '\\\\.\X:', nil].each do |bad|
      assert_raises(Problem) { settings.validate('paths' => { 'cd' => bad }) }
      assert_raises(Problem) { Targets.test_write(bad) }
    end
  end

  def test_startup_removes_only_empty_work_folders_before_monitoring
    old = File.join(@dir, 'Video-X-0123456789ab.partial')
    saved = File.join(@dir, 'Audio-Y-0123456789ab.partial')
    other = File.join(@dir, 'Something.partial')
    nested = File.join(@dir, 'Movie', 'Video-Y-0123456789ab.partial')
    file = File.join(@dir, 'Video-Z-0123456789ab.partial')
    [old, saved, other, nested].each { |p| FileUtils.mkdir_p(p) }
    File.write(File.join(saved, '.hidden'), 'keep')
    File.write(file, '')
    checks = Queue.new
    device = Object.new
    device.define_singleton_method(:probe) do |_|
      checks << File.exist?(old)
      ['Drive', nil]
    end
    @station = Station.new(@dir, device, @tools, interval: 0.02, autostart: false)
    cfg = @cfg.merge('drives' => ['X'], 'keep_partial' => true)
    @station.settings.define_singleton_method(:current) { cfg }
    @station.start
    refute Timeout.timeout(4) { checks.pop }
    assert_equal 'keep', File.read(File.join(saved, '.hidden'))
    assert File.file?(file)
    assert Dir.empty?(other)
    assert Dir.empty?(nested)
    assert @station.journal.recent.any? { |event| event[:message].include?('removed 1 empty') }
    Dir.mkdir(old)
    @station.start
    sleep 0.1
    assert Dir.empty?(old), 'A repeated start must never clean a running station'
  end

  def test_cleanup_respects_template_boundaries_and_skips_links
    base = File.join(@dir, 'Video [archive]')
    folder = 'Video-Z-0123456789ab.partial'
    parent = File.join(base, 'dvd_video', '2025-03-19', 'Z - Sample')
    orphan = File.join(parent, folder)
    wrong_type = File.join(base, 'other', '2025-03-19', 'Z - Sample', folder)
    wrong_date = File.join(base, 'dvd_video', 'misc', 'Z - Sample', folder)
    outside = File.join(@dir, 'outside', folder)
    [orphan, wrong_type, wrong_date, outside].each { |p| FileUtils.mkdir_p(p) }
    link = File.join(parent, 'Audio-Y-0123456789ab.partial')
    File.symlink(outside, link)
    File.symlink(File.dirname(outside), File.join(File.dirname(parent), 'X - Link'))
    journal = Journal.new(@dir, Settings.new(@dir))
    template = File.join(base, '{TYPE}', '{DATE}', '{DRIVE} - {LABEL}')
    WorkFolders.new(journal) { false }.clean('cd' => '', 'audio' => File.join(@dir, 'missing'),
                                            'dvd_video_mkv' => template)
    refute File.exist?(orphan)
    assert File.symlink?(link)
    [outside, wrong_type, wrong_date].each { |p| assert Dir.empty?(p) }
    refute File.exist?(File.join(@dir, 'missing'))
  end

  def test_real_dd_partial_last_block_and_matching_target
    File.binwrite(@disc[:source], Random.bytes(@disc[:size]))
    assert_equal 'completed', task.run[:state]
    assert FileUtils.compare_file(@disc[:source], @target)
    copy = task.run
    assert_equal 'completed', copy[:state]
    assert_equal @target.sub('.iso', ' (2).iso'), copy[:path]
    assert FileUtils.compare_file(@target, copy[:path])
    assert_empty Dir.glob("#{@dir}/*.partial")
    assert @updates.any? { |u| u[:bytes] == @disc[:size] }
  end

  def test_iso_defaults_and_saved_strict_mode
    settings = Settings.new(@dir)
    assert_equal 'windows', settings.current['iso_reader']
    assert_equal 95, settings.current['iso_min_percent']
    assert_raises(Problem) { settings.validate('iso_reader' => 'other.exe') }
    [0, -2, 100, 99.999, '95', nil].each do |bad|
      assert_raises(Problem) { settings.validate('iso_min_percent' => bad) }
    end
    assert settings.current['accept_short_iso']
    refute settings.current['keep_failed_iso']
    assert settings.validate('keep_partial' => true)['accept_short_iso']
    %w[accept_short_iso keep_failed_iso].each do |key|
      assert_raises(Problem) { settings.validate(key => 'false') }
    end
    settings.save('keep_failed_iso' => true, 'accept_short_iso' => false,
                  'iso_reader' => 'dd', 'iso_min_percent' => 99.99)
    cfg = Settings.new(@dir).current
    assert_equal ['dd', 99.99], cfg.values_at('iso_reader', 'iso_min_percent')
    assert cfg['keep_failed_iso']
    refute cfg['accept_short_iso']
    refute cfg['keep_partial']
  end

  def test_short_iso_with_clean_exit_is_optional_and_reports_the_real_size
    @disc[:size] = 100 * 2048
    File.binwrite(@disc[:source], Random.bytes(96 * 2048))
    @cfg['accept_short_iso'] = false
    assert_raises(Problem) { task.run }
    refute File.exist?(@target)
    @cfg['accept_short_iso'] = DEFAULTS.fetch('accept_short_iso')
    result = task.run
    assert_equal 'completed', result[:state]
    assert result[:size_warning]
    assert_equal 96 * 2048, result[:bytes]
    assert_equal 96.0, result[:percent]
    assert_includes result[:message], '196608 of 204800 bytes'
    assert_includes result[:message], '8192 bytes short'
    assert FileUtils.compare_file(@target, @disc[:source])
    assert_empty Dir.glob("#{@dir}/*.partial")
    # A previous file cannot provide evidence of a clean exit in this job.
    assert_equal @target.sub('.iso', ' (2).iso'), task.run[:path]
    assert FileUtils.compare_file(@target, @disc[:source])
  end

  def test_iso_threshold_is_strict_and_uses_saved_hundredths_on_both_paths
    @disc[:size] = 400 * 2048
    File.binwrite(@disc[:source], Random.bytes(389 * 2048)) # exactly 97.25%
    @cfg.merge!('iso_min_percent' => 97.25, 'retries' => 0)
    assert_raises(Problem) { task.run }
    assert_raises(NetworkCopyFailed) { network_task.run }
    refute File.exist?(@target)
    live = @cfg.merge('iso_min_percent' => 97.24, 'iso_reader' => 'windows')
    result = network_task(automation: -> { live }).run
    assert_includes result[:message], 'dd exit 0'
    assert_equal 97.25, result[:percent]
    assert FileUtils.compare_file(@target, @disc[:source])
    @cfg['iso_min_percent'] = 97.24
    assert task.run[:size_warning]
  end

  def test_windows_reader_requires_a_matching_final_record_even_above_threshold
    @cfg['iso_reader'] = 'windows'
    @disc[:size] = 100 * 2048
    bytes = 99 * 2048
    ["#{bytes} bytes written", "#{bytes} bytes complete", "#{bytes - 2048} bytes eof"].each do |report|
      runner = task
      runner.define_singleton_method(:execute) do |_args, _dir, **_options|
        File.truncate(@partial, bytes)
        report
      end
      assert_match(/could not confirm/, assert_raises(Problem) { runner.run }.message)
      refute File.exist?(@target)
    end
  end

  def test_windows_reader_source_failure_retries_same_section_without_reconnecting
    @cfg['iso_reader'] = 'windows'
    @disc[:size] = Task::BLOCK + 2048
    offsets = []
    runner = network_task
    runner.define_singleton_method(:execute) do |args, _dir, **_options|
      raise 'Unexpected reader' unless args[1] == RipStation::Task::WINDOWS_ISO_READER
      offset, length = args.last(2).map(&:to_i)
      offsets << offset
      raise RipStation::DiscReadFailed, 'Disc read failed' if offsets.size == 2
      File.truncate(@partial, offset + length)
      "#{length} bytes complete"
    end
    assert_equal 'completed', runner.run[:state]
    assert_equal [0, Task::BLOCK, Task::BLOCK], offsets
    assert @updates.any? { |u| u[:phase] == 'Retrying disc read' }
    refute @updates.any? { |u| u[:phase] == 'Reconnecting to NAS' }
  end

  def test_failed_iso_retention_never_relaxes_the_threshold_or_the_exit_code
    @cfg['keep_failed_iso'] = true
    @disc[:size] = 100 * 2048
    [94, 95].each do |sectors|
      File.binwrite(@disc[:source], Random.bytes(sectors * 2048))
      assert_raises(Problem) { task.run }
      assert FileUtils.compare_file(@updates.last[:path], @disc[:source])
      refute File.exist?(@target)
    end
    @tools[:dd] = executable("File.binwrite(ARGV[1][3..], 'x' * #{99 * 2048}); exit 1")
    assert_match(/exit 1/, assert_raises(Problem) { task.run }.message)
    assert_equal 99 * 2048, File.size(@updates.last[:path])
    @tools[:dd] = executable("File.binwrite(ARGV[1][3..], 'x' * #{101 * 2048})")
    assert_raises(Problem) { task.run }
    refute File.exist?(@target)
    assert_equal 4, Dir.glob("#{@dir}/*.iso.*.partial").length
    @disc[:kind] = 'audio'
    @tools[:cue] = executable('exit 1')
    assert_raises(Problem) { task.run }
    assert_empty Dir.glob("#{@dir}/Audio-*.partial")
  end

  def network_task(cancel: -> { false }, automation: -> { @cfg }, &same_disc)
    runner = Task.new(@tools, @disc, @cfg, cancel, ->(msg) { @log << msg },
                      same_disc: same_disc || -> { true }, automation: automation) { |attrs| @updates << attrs }
    runner.define_singleton_method(:network_image) { |target, size| super(target, size, chunk: Task::BLOCK) }
    runner.define_singleton_method(:network_destination?) { true }
    # Advance the retry clock without delaying the test or replacing dd.
    elapsed = 0.0
    runner.define_singleton_method(:clock) { elapsed }
    runner.define_singleton_method(:sleep) { |seconds| elapsed += seconds }
    runner
  end

  def test_network_disc_checks_resume_at_the_same_position_and_reset_after_success
    File.binwrite(@disc[:source], Random.bytes(@disc[:size]))
    @cfg['retries'] = 0
    responses = [false, true, nil, false, true, false, false, true]
    checks = []
    runner = network_task do
      refute File.exist?(@target)
      checks << [runner.clock, File.size(Dir.glob("#{@dir}/*.partial").fetch(0))]
      responses.fetch(checks.size - 1)
    end
    assert_equal 'completed', runner.run[:state]
    assert_equal [[0, 0], [5, 0], [5, Task::BLOCK], [10, Task::BLOCK], [15, Task::BLOCK],
                  [15, @disc[:size]], [20, @disc[:size]], [25, @disc[:size]]], checks
    assert_equal 2, @updates.count { |u| u[:phase] == 'Imaging' && u.key?(:bytes) }
    assert_equal 3, @log.count { |line| line.include?('Original disc confirmed') }
    assert @updates.any? { |u| u[:phase] == 'Waiting for disc check 3/3' && u[:speed] == 0 && u[:eta].nil? }
    assert FileUtils.compare_file(@target, @disc[:source])
  end

  def test_network_disc_check_wait_is_cancellable
    checks = 0
    runner = network_task(cancel: -> { runner.clock >= 0.25 }) do
      checks += 1
      false
    end
    assert_raises(Cancelled) { runner.run }
    assert_equal 1, checks
    assert_equal 0.25, runner.clock
    refute File.exist?(@target)
    assert_empty Dir.glob("#{@dir}/*.partial")
  end

  def test_network_short_iso_uses_disc_size_and_checks_identity_after_eof
    @cfg.merge!('accept_short_iso' => true, 'keep_failed_iso' => true, 'retries' => 0)
    @disc[:size] = Task::BLOCK + 16 * 2048
    # The first full checkpoint is already above 95%. Copy the tail too.
    File.binwrite(@disc[:source], Random.bytes(Task::BLOCK + 10 * 2048))
    checks = 0
    runner = network_task { (checks += 1) < 3 }
    assert_raises(Conflict) { runner.run }
    assert_equal 5, checks
    assert_equal 10, runner.clock
    refute File.exist?(@target)
    assert FileUtils.compare_file(@updates.last[:path], @disc[:source])
    result = network_task.run
    assert result[:size_warning]
    assert_equal File.size(@disc[:source]), result[:bytes]
    assert FileUtils.compare_file(@target, @disc[:source])
  end

  def test_network_does_not_accept_a_short_write_that_disagrees_with_dd
    @cfg.merge!('accept_short_iso' => true, 'retries' => 0)
    @disc[:size] = 100 * 2048
    @tools[:dd] = executable("File.binwrite(ARGV[1][3..], 'x' * 202752); warn '204800 bytes copied'")
    assert_raises(NetworkCopyFailed) { network_task.run }
    refute File.exist?(@target)
  end

  def test_network_retry_rewrites_only_unconfirmed_section
    @disc[:size] = 2 * Task::BLOCK + 2048
    File.binwrite(@disc[:source], Random.bytes(@disc[:size]))
    attempts = File.join(@dir, 'offsets')
    @tools[:dd] = executable(<<~RUBY)
      offset = ARGV.grep(/^skip=/).first.split('=').last.to_i
      File.open(#{attempts.inspect}, 'a') { |f| f << offset }
      if File.read(#{attempts.inspect}) == '01'
        File.open(ARGV[1][3..], 'ab') { |f| f.write('unconfirmed write' * 8192) }
        warn 'IO error: unexpected network failure'
        exit 1
      end
      exec(#{@tools[:dd].inspect}, *ARGV)
    RUBY
    @cfg['retries'] = 0
    current = @cfg
    runner = network_task(automation: -> { current }) do
      current = @cfg.merge('retries' => 1) if File.exist?(attempts)
      true
    end
    assert_equal 'completed', runner.run[:state]
    assert_equal '0112', File.read(attempts)
    assert_equal 5, runner.clock
    assert FileUtils.compare_file(@target, @disc[:source])
    assert @updates.any? { |u| u[:phase] == 'Reconnecting to NAS' && u[:bytes] == Task::BLOCK }
    assert_empty Dir.glob("#{@dir}/*.partial")
  end

  def test_network_wait_honors_saved_limits_without_resetting_elapsed_time
    @tools[:dd] = executable("File.unlink(ARGV[1][3..]); exit 1")
    changed = @cfg.merge('timeout' => 10)
    runner = network_task(automation: -> { runner.clock >= 6 ? changed : @cfg })
    error = assert_raises(NetworkCopyFailed) { runner.run }
    assert_match(/Cannot reconnect to NAS/, error.message)
    assert_equal 10, runner.clock

    changed = @cfg.merge('retries' => 0)
    runner = network_task(automation: -> { runner.clock >= 2 ? changed : @cfg })
    error = assert_raises(NetworkCopyFailed) { runner.run }
    assert_match(/exit 1/, error.message)
    assert_equal 5, runner.clock
  end

  def test_network_copy_rejects_disc_change_before_next_range
    File.binwrite(@disc[:source], Random.bytes(@disc[:size]))
    @cfg['retries'] = 10
    checks = 0
    runner = network_task { (checks += 1) == 1 }
    error = assert_raises(Conflict) { runner.run }
    assert_includes error.message, 'Disc missing or changed'
    assert_equal 4, checks
    assert_equal 10, runner.clock
    assert_equal 2, @log.count { |line| line.include?('Retrying in 5 seconds') }
    refute @updates.any? { |u| u[:bytes].to_i > Task::BLOCK }
    refute File.exist?(@target)
    assert_empty Dir.glob("#{@dir}/*.partial")
  end

  def sample_video(path, container)
    args = [@tools[:ffmpeg], '-v', 'error', '-nostdin', '-f', 'lavfi', '-i', 'testsrc2=size=352x288:rate=25',
            '-f', 'lavfi', '-i', 'sine=frequency=440', '-t', '1', '-c:v', 'mpeg1video', '-c:a', 'mp2', '-f', container, path]
    assert system(*args)
  end

  def test_vcd_and_svcd_remux_real_mpeg
    @disc.merge!(kind: 'vcd', root: File.join(@dir, 'source'), size: 0)
    @cfg['video_formats'] = { 'vcd' => 'mkv' }
    %w[MPEGAV/AVSEQ01.DAT MPEG2/AVSEQ02.MPG].each do |source|
      file = File.join(@disc[:root], source)
      FileUtils.mkdir_p(File.dirname(file))
      sample_video(file, 'mpeg')
    end
    assert_equal 'vcd', Media.video_kind(@disc[:root])
    result = task.run
    assert_equal 'completed', result[:state]
    assert_equal ['Track 01.mkv', 'Track 02.mkv'].push(VideoVerification::FILE).sort, Dir.children(result[:path]).sort
    reads = @updates.filter_map { |u| u[:timing] }
    assert_equal 2, reads.length
    assert_equal reads.last[:total], reads.first.dig(:later, :vcd)
    assert_equal 0, reads.last.dig(:later, :vcd)
    refute File.exist?(@target)
    assert_equal result[:path] + ' (2)', task.run[:path]
  end

  def test_makemkv_saves_only_selected_title_by_robot_id
    @disc[:kind] = 'bluray_video'
    @cfg['video_formats'] = { 'bluray_video' => 'mkv' }
    movie = File.join(@dir, 'sample.mkv')
    sample_video(movie, 'matroska')
    @tools[:makemkv] = executable(<<~RUBY)
      if ARGV[-2, 2] == %w[info dev:X:]
        puts 'TINFO:7,9,0,"0:51:00"', 'TINFO:7,16,0,"00002.mpls"', 'TINFO:7,8,0,"6"'
        puts 'TINFO:9,9,0,"0:52:00"', 'TINFO:9,16,0,"00003.mpls"'
        exit
      end
      abort 'wrong title' unless ARGV[-4,3] == %w[mkv dev:X: 7]
      File.binwrite('title_t07.mkv', File.binread(#{movie.inspect}))
      puts 'MSG:5036,260,1,"Saved","%1","1"'
    RUBY
    titles = nil
    result = Task.new(@tools, @disc, @cfg, -> { false }, ->(_) {}, select_titles: true) do |event|
      next unless event[:stereo_titles]
      titles = event[:stereo_titles]
      titles.select('00003.mpls', false)
    end.run
    assert_equal %w[completed skipped], titles.snapshot.map { |t| t[:state] }
    assert_equal 6, titles.snapshot.first[:chapters]
    assert_equal ['Film & Archive_t07.mkv'], Dir.children(result[:path]).grep(/\.mkv$/)
    assert_includes result[:video_report], 'Video timing report'
  end

  def test_makemkv_all_titles_per_drive_and_minimum_length
    movie = File.join(@dir, 'fixture.mkv')
    sample_video(movie, 'matroska')
    @cfg['min_minutes'] = 7
    @tools[:makemkv] = executable(<<~RUBY)
      require 'fileutils'
      abort 'bad arguments' unless ARGV[-4,3] == %w[mkv dev:X: all] && ARGV.include?('--minlength=420')
      puts 'PRGV:1,50,100'
      %w[title_t00.mkv title_t101.mkv].each { |name| FileUtils.copy_file(#{movie.inspect}, File.join(ARGV.last, name)) }
      puts 'MSG:5036,260,1,"Kopie abgeschlossen","%1","2"'
    RUBY
    %w[dvd_video bluray_video bluray_uhd].each do |kind|
      @disc.merge!(kind: kind, label: kind)
      @cfg['video_formats'] = { kind => 'mkv' }
      worker = task
      worker.instance_variable_set(:@final_name, -> { 'Märchen (2024)' })
      result = worker.run
      assert_equal 'completed', result[:state]
      assert_equal ['Märchen (2024)_t00.mkv', 'Märchen (2024)_t101.mkv'].push(VideoVerification::FILE).sort, Dir.children(result[:path]).sort
      assert_equal 2 * File.size(movie), result[:bytes]
      assert_equal 'MakeMKV saved 2 titles · MKV verification passed', result[:message]
    end
    assert @updates.any? { |u| u[:percent] == 50 && u[:position] == 50 }
    assert_empty @log
  end

  def test_makemkv_folder_indexes_are_literal_arguments_and_cannot_be_imaged
    movie = File.join(@dir, 'fixture.mkv')
    sample_video(movie, 'matroska')
    root = '\\\\NAS\Films\Kino & Öl [2024]'
    @disc.merge!(letter: 'Folder1', root: root, folder: root)
    { 'bluray_video' => 'BDMV\index.bdmv', 'bluray_uhd' => 'BDMV\index.bdmv',
      'dvd_video' => 'VIDEO_TS\VIDEO_TS.IFO' }.each do |kind, index|
      @disc.merge!(kind: kind, label: kind)
      @cfg['video_formats'] = { kind => 'iso' }
      assert_match(/require MKV/, assert_raises(Problem) { task.run }.message)
      @cfg['video_formats'] = { kind => 'mkv' }
      @tools[:makemkv] = executable(<<~RUBY)
        require 'fileutils'
        abort 'bad input' unless ARGV[-4,3] == ['mkv', #{"file:#{root}\\#{index}".inspect}, 'all']
        FileUtils.copy_file(#{movie.inspect}, File.join(ARGV.last, 'title_t00.mkv'))
        puts 'MSG:5036,260,1,"Saved","%1","1"'
      RUBY
      result = task.run
      assert_equal 'completed', result[:state]
      assert_equal ["#{kind}_t00.mkv"].push(VideoVerification::FILE).sort, Dir.children(result[:path]).sort
    end
  end

  def test_movie_search_uses_parent_folder_over_embedded_title
    movies = Movies.new(@dir)
    movies.define_singleton_method(:disc_title) { |_root| 'Unrelated title' }
    queries = []
    movies.define_singleton_method(:lookup) { |*args| queries << args; [] }
    movies.identify({ folder: 'D:\Movies\Example (2024)', label: 'Example (2024)', kind: 'bluray_video' }, 'imdb')
    assert_equal [['imdb', 'Example', '2024']], queries
  end

  def test_3d_disc_as_2d_mkv_uses_regular_bluray_folder_and_keeps_base_view
    @disc.merge!(kind: 'bluray_3d', image_path: '\\\\nas\Images\Film & Archive.iso')
    @cfg['min_minutes'] = 7
    @cfg['video_formats'] = { 'bluray_video' => 'iso', 'bluray_3d' => 'mkv_2d' }
    @cfg['paths']['bluray_video_mkv'] = File.join(@dir, '{TYPE}')
    refute Targets.preview?(@cfg, @disc)
    movie, sub, chapters = %w[fixture.mkv captions.srt chapters.txt].map { |name| File.join(@dir, name) }
    File.write(sub, "1\n00:00:00,000 --> 00:00:00,900\nExample\n\n")
    File.write(chapters, ";FFMETADATA1\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND=1000\ntitle=Example\n")
    assert system(@tools[:ffmpeg], '-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=s=160x90:d=1',
                  '-f', 'lavfi', '-i', 'color=blue:s=160x90:d=1', '-f', 'lavfi', '-i', 'sine=d=1',
                  '-i', sub, '-i', chapters, '-map', '0:v', '-map', '1:v', '-map', '2:a', '-map', '3:s',
                  '-map_chapters', '4', '-c:v', 'libx264', '-c:a', 'flac', '-c:s', 'copy',
                  '-metadata:s:v:0', 'stereo_mode=left_right', movie)
    @tools[:makemkv] = executable(<<~RUBY)
      abort 'bad source' unless ARGV[-4,3] == ['mkv', #{"iso:#{@disc[:image_path]}".inspect}, 'all']
      abort 'bad length' unless ARGV.include?('--minlength=420')
      File.binwrite('Film.mkv', File.binread(#{movie.inspect}))
      puts 'MSG:5036,260,1,"Saved","%1","1"'
    RUBY
    result = task.run
    assert_equal 'completed', result[:state]
    assert_equal File.join(@dir, 'bluray_video', @disc[:label]), result[:path]
    assert_equal ['Film.mkv'].push(VideoVerification::FILE).sort, Dir.children(result[:path]).sort
    output = File.join(result[:path], 'Film.mkv')
    timings = @updates.filter_map { |u| u[:timing] }
    assert_equal :remux_2d, timings.last[:kind]
    assert_equal File.size(movie), timings.last[:total]
    assert @updates.any? { |u| u[:position].to_f.positive? && u[:percent].between?(75, 99.9) }
    data = JSON.parse(IO.popen([@tools[:ffprobe], '-v', 'error', '-show_streams', '-show_chapters',
                               '-of', 'json', output], &:read))
    assert_equal %w[h264 flac subrip], data['streams'].map { |s| s['codec_name'] }
    assert_includes [nil, 'mono'], data['streams'].first.dig('tags', 'stereo_mode')
    assert_equal 'Example', data['chapters'].first.dig('tags', 'title')
    frames = [movie, output].map do |path|
      IO.popen([@tools[:ffmpeg], '-v', 'error', '-i', path, '-map', '0:v:0', '-f', 'rawvideo', '-'], 'rb', &:read)
    end
    refute_empty frames.first
    assert frames.first == frames.last, 'The decoded base view changed'
  end

  def test_makemkv_localized_summary_and_errors
    @disc[:kind] = 'dvd_video'
    @cfg['video_formats'] = { 'dvd_video' => 'mkv' }
    movie = File.join(@dir, 'sample.mkv')
    sample_video(movie, 'matroska')
    @tools[:makemkv] = executable(<<~RUBY)
      File.binwrite('Film.mkv', File.binread(#{movie.inspect}))
      puts 'PRGV:65536,65536,65536'
      puts 'MSG:5005,128,1,"1 Titel wurden gesichert","%1 Titel wurden gesichert","1"'
      puts 'MSG:5036,260,1,"Das Kopieren wurde abgeschlossen. 1 Titel wurden gesichert.","%1","1"'
    RUBY
    assert_equal 'MakeMKV saved 1 title · MKV verification passed', task.run[:message]
    assert_empty @log
    @tools[:makemkv] = executable(<<~RUBY)
      puts 'PRGV:0,0,65536'
      puts 'MSG:2024,16777216,1,"Unknown device - Y:","Unknown device - %1","Y:"'
      exit 11
    RUBY
    error = assert_raises(Problem) { task.run }
    assert_equal 'mock tool failed (exit 11) · Unknown device - Y:', error.message
    assert_empty @log
  end

  def test_failed_title_or_invalid_mkv_is_never_published
    @disc[:kind] = 'bluray_uhd'
    @cfg['video_formats'] = { 'bluray_uhd' => 'mkv' }
    ['MSG:5037,516,2,"Partial","%1 %2","1","1"', 'MSG:5036,260,1,"Missing","%1","2"',
     'MSG:5036,260,1,"Invalid","%1","1"', 'No summary'].each do |summary|
      @tools[:makemkv] = executable("File.write('Broken.mkv','broken')\nputs #{summary.inspect}")
      assert_raises(Problem) { task.run }
      refute File.exist?(File.join(@dir, @disc[:label]))
      assert_empty Dir.glob("#{@dir}/*.partial")
    end
  end

  def test_retention_removes_only_the_finished_jobs_empty_work_directory
    @disc[:kind] = 'dvd_video'
    @cfg.merge!('video_formats' => { 'dvd_video' => 'mkv' }, 'keep_partial' => true)
    other = File.join(@dir, 'Video-Y-0123456789ab.partial')
    Dir.mkdir(other)
    @tools[:makemkv] = executable('exit 1')
    assert_raises(Problem) { task.run }
    assert_equal [other], Dir.glob("#{@dir}/*.partial")
    refute @log.any? { |s| s.include?('Incomplete output retained') }

    @tools[:makemkv] = executable("File.write('.hidden', 'keep'); exit 1")
    assert_raises(Problem) { task.run }
    retained = Dir.glob("#{@dir}/Video-X-*.partial").fetch(0)
    assert_equal 'keep', File.read(File.join(retained, '.hidden'))
    assert_includes @log, "Incomplete output retained at #{retained}"
    assert Dir.empty?(other)
  end

  def test_cancelled_empty_audio_folder_is_removed_even_with_retention
    @disc[:kind] = 'audio'
    @cfg['keep_partial'] = true
    @tools[:cue] = executable('exit 0')
    cancel = -> { @updates.any? { |u| u[:phase] == 'Reading audio' } }
    assert_raises(Cancelled) { task(cancel).run }
    assert_empty Dir.glob("#{@dir}/Audio-*.partial")
  end

  def test_real_dd_short_source_even_on_success
    File.binwrite(@disc[:source], 'small')
    assert_match(/Size mismatch/, assert_raises(Problem) { task.run }.message)
    refute File.exist?(@target)
    assert_empty Dir.glob("#{@dir}/*.partial")
    @cfg['keep_partial'] = true
    assert_raises(Problem) { task.run }
    assert_equal 'small', File.read(Dir.glob("#{@dir}/*.partial").fetch(0))
  end

  def test_conflict_never_overwrites
    File.write(@target, 'existing')
    Dir.mkdir(@target.sub('.iso', ' (2).iso'))
    File.binwrite(@disc[:source], Random.bytes(@disc[:size]))
    assert_equal @target.sub('.iso', ' (3).iso'), task.run[:path]
    assert_equal 'existing', File.read(@target)
    File.write(@disc[:source], 'concurrent')
    assert_raises(Conflict) { task.publish(@disc[:source], @target) }
    assert_equal 'existing', File.read(@target)
  end

  def test_nonzero_exit_with_full_output
    @tools[:dd] = executable("File.binwrite(ARGV[1][3..], 'x' * #{@disc[:size]}); exit 7")
    assert_match(/exit 7/, assert_raises(Problem) { task.run }.message)
    refute File.exist?(@target)
  end

  def test_terminate_stall_and_cancel
    @tools[:dd] = executable('sleep 30')
    @cfg['timeout'] = 0.2
    Timeout.timeout(6) do
      assert_match(/No progress/, assert_raises(Problem) { task.run }.message)
      ticks = 0
      assert_raises(Cancelled) { task(-> { (ticks += 1) > 1 }).run }
    end
    refute File.exist?(@target)
  end

  def test_live_stall_timeout_counts_time_since_last_progress
    now = 0
    current = @cfg
    runner = Task.new(@tools, @disc, @cfg, -> { false }, ->(_) {}, automation: -> { current })
    runner.define_singleton_method(:clock) { now }
    error = Timeout.timeout(5) do
      assert_raises(Problem) do
        runner.execute([RbConfig.ruby, '-e', 'sleep 30'], @dir) do
          now += 11
          current = @cfg.merge('timeout' => 10) if now > 11
          :unchanged
        end
      end
    end
    assert_equal 'No progress for 10 seconds', error.message
    assert_equal 22, now
  end

  def test_cue_frames_and_invalid_data
    sheet = CueSheet.new("TRACK 01 AUDIO\nINDEX 01 00:02:00\nTRACK 02 AUDIO\nINDEX 01 02:10:33")
    assert_equal [0, 128 * 75 + 33], sheet.tracks.map { |t| t[:frame] }
    assert_raises(Problem) { CueSheet.new("TRACK 01 AUDIO\nINDEX 01 00:61:01") }
    assert_raises(Problem) { CueSheet.new("TRACK 01 AUDIO\nINDEX 01 01:00:00\nTRACK 02 AUDIO\nINDEX 01 00:10:00") }
  end

  def test_audio_tool_reporting_errors_with_success_status
    @disc[:kind] = 'mixed'
    @tools[:cue] = executable("puts 'Results     : 3.01x; 00002 errors; 00:01:00'")
    assert_match(/error-free/, assert_raises(Problem) { task.run }.message)
    assert_empty Dir.glob("#{@dir}/*.partial")
  end

  def test_audio_split_and_actual_encodes
    @disc[:kind] = 'audio'
    @cfg['audio_always'] = true
    @tools[:cue] = executable(<<~'RUBY')
      abort 'Expected Burst without C2' unless ARGV == %w[-B -C 0 -D X:]
      pcm = "\0".b * 44100 * 4 * 2
      header = ['RIFF', pcm.size+36, 'WAVEfmt ', 16, 1, 2, 44100, 176400, 4, 16, 'data', pcm.size]
      File.binwrite('audio.wav', header.pack('a4Va8VvvVVvva4V') + pcm)
      File.write('audio.cue', <<~CUE)
        PERFORMER "Example"
        TITLE "Test"
        FILE "audio.wav" WAVE
        TRACK 1 AUDIO
          TITLE "First"
          INDEX 01 00:00:00
        TRACK 02 AUDIO
          PERFORMER "Band / Guest"
          TITLE "Second"
          INDEX 01 00:01:00
      CUE
      File.write('audio.log', 'Example log')
      puts 'Results     : 2.45x; 00000 errors; 00:01:00'
    RUBY
    %w[wav flac mp3].each do |ext|
      @cfg['format'] = ext
      @cfg['paths']['audio'] = File.join(@dir, ext)
      album = task.run[:path]
      expected = ['01 - Example - First.' + ext, '02 - Band _ Guest - Second.' + ext, 'AudioRipCorrectionReport.txt']
      assert_equal expected.sort, Dir.children(album).sort
      assert_equal 5, File.binread(File.join(album, AudioReport::FILE)).scan('Example log').length
      magic = File.binread(File.join(album, "01 - Example - First.#{ext}"), 4)
      assert magic.start_with?({ 'wav' => 'RIFF', 'flac' => 'fLaC', 'mp3' => 'ID3' }.fetch(ext))
    end
  end

  def test_concurrent_workers_and_queue
    @station = Station.new(@dir, Demo.new, {}, interval: 0.02)
    wait_for { @station.snapshot[:drives].count { |d| d[:state] == 'running' } == 2 }
    doc = JSON.parse(@station.export_backup(history: true, logs: true))
    assert_raises(Problem) { @station.preview_backup(doc, local: true) }
    assert_raises(Problem) { @station.configure(@station.settings.current.merge('drives' => [])) }
    @station.command('pause')
    @station.command('insert', 'Z', 'cd')
    wait_for { @station.snapshot[:drives].last[:state] == 'ready' }
    @station.command('cancel_all')
    wait_for { @station.journal.jobs.size == 2 }
    assert @station.journal.jobs.all? { |job| job[:state] == 'cancelled' }
    @station.command('resume')
    @station.command('retry','X')
    wait_for { @station.snapshot[:drives].count { |d| d[:state] == 'running' } == 2 }
    assert_raises(Problem) { @station.command('eject', 'X') }
    assert_raises(Problem) { @station.exclusive { flunk } }
  end

  def start_iso_worker(options = {}, waits = nil, probe = nil)
    device = Object.new
    disc = @disc
    ejected = @ejected = []
    probe ||= lambda do |letter|
      ['Drive', letter == 'X' ? disc : disc.merge(letter: letter, label: "Film #{letter}", id: letter)]
    end
    device.define_singleton_method(:probe, &probe)
    device.define_singleton_method(:eject) { |letter| ejected << letter }
    @station = Station.new(@dir, device, @tools, interval: 0.02)
    if waits
      @station.define_singleton_method(:wait_for_drive) do |_, phase, cancel, seconds = Task::RETRY_SECONDS|
        waits << [phase, seconds]
        !cancel.call
      end
    end
    # Map the initial empty destinations to the test directory.
    local_paths = @cfg.fetch('paths')
    @station.settings.define_singleton_method(:current) do
      saved = super()
      saved['paths'].values.all?(&:empty?) ? saved.merge('paths' => local_paths) : saved
    end
    settings = { 'drives' => ['X'], 'eject_success' => false, 'movie_naming' => 'local',
                 'iso_reader' => 'dd' }.merge(options)
    @station.configure(settings)
    yield settings if block_given?
    wait_for(24) { @station.journal.jobs.size == settings['drives'].size }
  end

  def test_drive_y_waits_after_detection_and_before_makemkv_retry
    @disc[:kind] = 'dvd_video'
    times = File.join(@dir, 'attempts')
    @tools[:makemkv] = executable(<<~RUBY)
      abort 'wrong drive' unless ARGV.include?('dev:Y:')
      File.open(#{times.inspect}, 'a') { |f| f.puts Process.clock_gettime(Process::CLOCK_MONOTONIC) }
      warn 'MSG:2024,16777216,1,"Unknown device - Y:"'
      exit 11
    RUBY
    waits = []
    start_iso_worker({ 'drives' => ['Y'], 'video_formats' => { 'dvd_video' => 'mkv' }, 'retries' => 0 }, waits)
    assert_equal 11, File.readlines(times).size
    assert_equal ['Starting', 10], waits.first
    assert_equal (1..10).map { |i| ["Disc access retry #{i} of 10", 10] }, waits.drop(1)
    assert_match(/exit 11/, @station.journal.jobs.first[:message])
    assert_empty Dir.glob("#{@dir}/Video-*.partial")
  end

  def test_drive_settles_before_metadata_and_recovers_on_last_access_retry
    waits = []
    reads = 0
    disc = @disc
    File.binwrite(disc[:source], Random.bytes(disc[:size]))
    probe = lambda do |_, &ready|
      next ['Drive', nil, 7] if ready && !ready.call(7)
      reads += 1
      raise RipStation::DriveNotReady, 'Drive busy' if reads <= 10
      ['Drive', disc]
    end
    start_iso_worker({ 'retries' => 0 }, waits, probe)
    assert_equal ['Reading disc', 10], waits.first
    assert_equal (1..10).map { |i| ["Disc access retry #{i} of 10", 10] }, waits.drop(1)
    assert_equal 'completed', @station.journal.jobs.first[:state]
    assert FileUtils.compare_file(disc[:source], @target)
  end

  def test_initial_confirmation_tolerates_temporary_failures_but_rejects_replacement
    waits = []
    disc = @disc
    calls = 0
    probe = lambda do |_, &monitor|
      next ['Drive', disc] if monitor
      calls += 1
      raise Errno::EBUSY if calls == 1
      next ['Drive', nil] if calls == 2
      next ['Drive', disc.merge(uncertain: true)] if calls == 3
      ['Drive', disc.merge(id: 2)]
    end
    start_iso_worker({ 'eject_error' => false }, waits, probe)
    assert_equal [10] * 4, waits.map(&:last)
    assert_match(/Disc missing or changed/, @station.journal.jobs.first[:message])
    refute File.exist?(@target)
    assert_empty @ejected
  end

  def test_busy_iso_input_retries_even_with_job_retries_disabled
    waits = []
    @tools[:dd] = executable(<<~'RUBY')
      unless File.exist?('opened')
        File.write('opened', '')
        File.write(ARGV[1][3..], '')
        abort "failed to open #{ARGV[0][3..]}: device is not ready"
      end
      File.binwrite(ARGV[1][3..], 'x' * ARGV[3][6..].to_i)
    RUBY
    start_iso_worker({ 'retries' => 0, 'keep_failed_iso' => true }, waits)
    assert_equal [['Starting', 10], ['Disc access retry 1 of 10', 10]], waits
    assert_equal 'completed', @station.journal.jobs.first[:state]
    assert_empty Dir.glob("#{@dir}/*.partial")
  end

  def test_eject_interrupts_pre_metadata_wait
    device = Object.new
    ejected = false
    device.define_singleton_method(:probe) do |_, &ready|
      next ['Drive', nil] if ejected
      next ['Drive', nil, 1] unless ready.call(1)
      raise 'Unexpected metadata read'
    end
    device.define_singleton_method(:eject) { |_| ejected = true }
    @station = Station.new(@dir, device, @tools, interval: 0.02)
    @station.configure({ 'drives' => ['X'] })
    wait_for { @station.snapshot[:drives].first[:message] == 'Reading disc in 10s' }
    @station.command('eject', 'X')
    wait_for(2) { @station.snapshot[:drives].first[:state] == 'empty' }
    assert ejected
    assert_empty @station.journal.jobs
  end

  def test_disc_metadata_names_the_finished_iso_and_preserves_original_label
    @disc.merge!(kind: 'bluray_video', root: File.join(@dir, 'disc-root'), label: 'Disc-123456ABCD')
    folder = File.join(@disc[:root], 'BDMV', 'META', 'DL')
    FileUtils.mkdir_p(folder)
    File.write(File.join(folder, 'bdmt_deu.xml'), <<~XML)
      <disclib xmlns:di="urn:bluray:discinfo">
        <di:discinfo><di:title><di:name>Kino: Grüße (2024)</di:name></di:title></di:discinfo>
      </disclib>
    XML
    File.binwrite(@disc[:source], Random.bytes(@disc[:size]))
    start_iso_worker
    job = @station.journal.jobs.first
    assert_equal 'Disc-123456ABCD', job[:label]
    assert_equal 'Kino: Grüße (2024)', job[:display_title]
    assert_equal job[:display_title], @station.snapshot[:drives].first[:display_title]
    assert_equal File.join(@dir, 'Kino - Grüße (2024).iso'), job[:path]
    assert_equal ['Kino - Grüße (2024).iso'], job[:suggestions]
    assert FileUtils.compare_file(@disc[:source], job[:path])
  end

  def test_movie_edits_survive_late_search_results_and_the_final_move
    @disc.merge!(kind: 'bluray_video', label: 'SAMPLE_BD')
    File.binwrite(@disc[:source], Random.bytes(@disc[:size]))
    start_iso_worker('eject_success' => true) do
      station = @station
      edits = []
      movies = station.instance_variable_get(:@movies)
      movies.define_singleton_method(:identify) do |*args, &local|
        local.call('Initial film')
        row = station.snapshot[:drives].first
        edits << row[:media_title]
        station.rename(row[:job_id], 'My title: First', preview: false, title: true)
        { name: 'Late match', suggestions: ['Late match'], source: 'Disc metadata' }
      end
      device = station.instance_variable_get(:@device)
      device.define_singleton_method(:eject) do |_|
        row = station.snapshot[:drives].first
        edits << row[:display_title]
        edits << File.exist?(row[:path])
        station.rename(row[:job_id], 'My title: Second', preview: false, title: true)
      end
      File.write(File.join(@dir, 'My title - Second.iso'), 'existing')
      wait_for(15) { station.journal.jobs.any? }
      assert_equal ['Initial film', 'My title: First', true], edits
    end
    job = @station.journal.jobs.first
    assert_equal 'completed', job[:state]
    assert_equal 'SAMPLE_BD', job[:label]
    assert_equal ['Late match.iso'], job[:suggestions]
    assert_equal 'My title: Second', job[:display_title]
    assert_equal File.join(@dir, 'My title - Second (2).iso'), job[:path]
    assert_equal 'existing', File.read(File.join(@dir, 'My title - Second.iso'))
    assert FileUtils.compare_file(@disc[:source], job[:path])
    refute File.exist?(File.join(@dir, 'My title - First.iso'))
  end

  def test_imdb_picker_updates_an_automatic_match_before_publishing
    @disc.merge!(kind: 'dvd_video', label: 'SAMPLE_FILM_2024_DVD')
    File.binwrite(@disc[:source], Random.bytes(@disc[:size]))
    start_iso_worker('movie_naming' => 'imdb', 'eject_success' => true) do
      movies = @station.instance_variable_get(:@movies)
      movies.define_singleton_method(:search_imdb) do |path|
        title = path.include?('Other') ? 'Other: Film' : 'Sample Film'
        { 'd' => [{ 'id' => 'tt1234567', 'qid' => 'movie', 'l' => title, 'y' => 2024,
                     'i' => { 'imageUrl' => 'https://m.media-amazon.com/images/M/MV5abc@@._V1_.jpg' } },
                   { 'id' => 'tt1234568', 'qid' => 'movie', 'l' => title, 'y' => 2019 }] }
      end
      movies.define_singleton_method(:poster) { |_| "\xff\xd8\xff".b }
      @web = Web.new(@station, port: 0, home: @dir)
      @thread = Thread.new { @web.start }
      http = AdminClient.setup(@web)
      headers = { 'Content-Type' => 'application/json', 'X-RipStation' => '1' }
      @station.instance_variable_get(:@device).define_singleton_method(:eject) do |_|
        row = JSON.parse(http.get('/api/status').body)['drives'].first
        id = row.fetch('job_id')
        raise 'Missing automatic title' unless row['output_name'] == 'Sample Film (2024).iso' &&
                                               row.dig('imdb_matches', 0, 'name') == 'Sample Film (2024)'
        reply = http.post('/api/movie-search', JSON.generate(id: id, query: 'Other Film'), headers)
        raise 'Missing alternatives' unless JSON.parse(reply.body).size == 2
        current = JSON.parse(http.get('/api/status').body)['drives'].first
        raise 'First search result not applied' unless current['output_name'] == 'Other - Film (2024).iso'
        raise 'Stale results' unless current.dig('imdb_matches', 1, 'name') == 'Other: Film (2019)'
        poster = http.get("/api/artwork/movie/#{id}/MV5abc%40%40")
        raise 'Poster unavailable' unless poster.code == '200' && poster.content_type == 'image/jpeg'
        raise 'Unknown poster allowed' unless http.get("/api/artwork/movie/#{id}/other").code == '404'
      end
    end
    job = @station.journal.jobs.first
    assert_equal 'Other: Film (2024)', job[:display_title]
    assert_equal File.join(@dir, 'Other - Film (2024).iso'), job[:path]
    assert FileUtils.compare_file(@disc[:source], job[:path])
    assert_raises(Problem) { @station.movie_search(job[:job_id], 'Other Film') }
  end

  def test_cancel_during_start_delay_never_runs_the_tool
    @tools[:dd] = executable("File.write('unexpected', '')")
    start_iso_worker do
      wait_for { @station.snapshot[:drives].first[:phase].to_s.start_with?('Starting in ') }
      @station.command('cancel', 'X')
      wait_for(2) { @station.journal.jobs.any? }
    end
    assert_equal 'cancelled', @station.journal.jobs.first[:state]
    refute File.exist?(File.join(@dir, 'unexpected'))
  end

  def test_disc_removed_during_start_delay_never_runs_the_tool
    @tools[:dd] = executable("File.write('unexpected', '')")
    waits = []
    disc = @disc
    probe = ->(_, &monitor) { ['Drive', monitor ? disc : nil] }
    start_iso_worker({}, waits, probe)
    assert_equal [10] * 11, waits.map(&:last)
    assert_match(/Disc missing or changed/, @station.journal.jobs.first[:message])
    refute File.exist?(File.join(@dir, 'unexpected'))
  end

  def test_saved_automation_applies_to_two_running_copies
    @tools[:dd] = executable(<<~RUBY)
      File.binwrite(ARGV[1][3..], 'x' * #{@disc[:size] - 2048})
      sleep 0.01 until File.exist?('resume')
      exit 7 if ARGV[1].include?('Film Y.iso')
    RUBY
    start_iso_worker('drives' => %w[X Y], 'eject_success' => true, 'accept_short_iso' => false) do |settings|
      wait_for(16) { Dir.glob("#{@dir}/*.partial").size == 2 }
      assert_equal %w[running running], @station.snapshot[:drives].map { |d| d[:state] }
      id = @station.snapshot[:drives].first.fetch(:job_id)
      title = 'Example Film: Chapter Two (2024) - IMDb'
      assert_equal 'Example Film - Chapter Two (2024).iso', @station.rename(id, title, preview: true)[:name]
      assert_nil @station.snapshot[:drives].first[:output_name]
      assert @station.rename(id, title, preview: false)[:pending]
      assert_equal 'Example Film - Chapter Two (2024).iso', @station.snapshot[:drives].first[:display_title]
      assert_equal 2, Dir.glob("#{@dir}/*.partial").size
      assert_empty Dir.glob("#{@dir}/*.iso")
      @station.configure(settings.merge('accept_short_iso' => true, 'keep_failed_iso' => true,
                                        'eject_success' => false, 'eject_error' => true, 'retries' => 0))
      File.write(File.join(@dir, 'resume'), '')
    end
    jobs = @station.journal.jobs.to_h { |job| [job[:drive], job] }
    assert_equal 'completed', jobs['X'][:state]
    assert jobs['X'][:size_warning]
    original = File.join(@dir, 'Example Film - Chapter Two (2024).iso')
    assert_equal original, jobs['X'][:path]
    assert_equal @disc[:size] - 2048, File.size(original)
    File.write(@target, 'prior')
    renamed = @station.rename(jobs['X'][:job_id], 'Film & Archive.ISO', preview: false)
    assert_equal 'Film & Archive (2).iso', renamed[:name]
    assert_equal 'prior', File.read(@target)
    refute File.exist?(original)
    updated = @station.journal.jobs.find { |job| job[:drive] == 'X' }
    assert_equal @target.sub('.iso', ' (2).iso'), updated[:path]
    assert_equal renamed[:name], updated[:display_title]
    assert_equal 1, @station.journal.counts['completed']
    assert_equal 'failed', jobs['Y'][:state]
    assert_match(/exit 7/, jobs['Y'][:message])
    assert_equal [jobs['Y'][:path]], Dir.glob("#{@dir}/*.partial")
    assert_equal ['Y'], @ejected
  end

  def test_live_retry_keeps_original_output_and_uses_updated_retention
    @disc[:kind] = 'dvd_video'
    @tools[:dd] = executable(<<~'RUBY')
      File.open('attempts', 'a') { |f| f << 'a' }
      if File.size('attempts') == 1
        File.binwrite(ARGV[1][3..], 'partial')
        sleep 0.01 until File.exist?('resume')
        exit 1
      end
      File.binwrite(ARGV[1][3..], 'x' * ARGV[3][6..].to_i)
    RUBY
    start_iso_worker('retries' => 0) do |settings|
      wait_for(16) { Dir.glob("#{@dir}/*.partial").one? }
      id = @station.snapshot[:drives].first.fetch(:job_id)
      @station.rename(id, 'Live title', preview: false)
      @station.configure(settings.merge('retries' => 1, 'keep_partial' => true, 'eject_success' => true,
                                        'video_formats' => { 'dvd_video' => 'mkv' },
                                        'paths' => { 'dvd_video' => 'D:\Next' }))
      File.write(File.join(@dir, 'resume'), '')
    end
    assert_equal 'completed', @station.journal.jobs.first[:state]
    assert_equal 'aa', File.read(File.join(@dir, 'attempts'))
    assert_equal 'partial', File.binread(Dir.glob("#{@dir}/*.partial").fetch(0))
    assert_equal @disc[:size], File.size(File.join(@dir, 'Live title.iso'))
    refute File.exist?(@target)
    assert_equal ['X'], @ejected
  end

  def test_worker_logs_short_image_as_completed_with_a_size_warning
    # Reproduce a single missing sector with a sparse file.
    @disc[:size] = 6_840_150_016
    @tools[:dd] = executable("File.open(ARGV[1][3..], 'wb') { |f| f.truncate(6_840_147_968) }")
    start_iso_worker
    job = @station.journal.jobs.first
    assert_equal 'completed', job[:state]
    assert job[:size_warning]
    assert_equal 1, @station.journal.counts['completed']
    assert_equal @disc[:size] - 2048, job[:bytes]
    assert_equal @target, job[:path]
    assert_equal @disc[:size], job[:size]
    assert_operator @station.snapshot[:drives].first[:percent], :<, 100
    assert_equal 5, @station.snapshot[:drives].first[:percent_digits]
    entry = @station.journal.recent.find { |row| row[:message] == job[:message] }
    assert_equal 'warning', entry[:level]
    assert_includes entry[:message], '99.99997%'
    assert_includes entry[:message], '2048 bytes short'
  end

  def test_worker_records_the_retained_iso_path_on_failure
    File.binwrite(@disc[:source], 'short')
    start_iso_worker('keep_failed_iso' => true, 'retries' => 0)
    job = @station.journal.jobs.first
    assert_equal 'failed', job[:state]
    assert_equal 5, job[:bytes]
    assert_match(/\.partial\z/, job[:path])
    assert_equal 'short', File.binread(job[:path])
    refute File.exist?(@target)
  end

  def test_worker_retries_same_disc_and_suppresses_duplicate_processing
    disc = @disc
    @tools[:dd] = executable(<<~'RUBY')
      counter = ARGV[1][3..].split('.iso.').first + '.attempts'
      File.open(counter,'a') { |f| f << 'a' }
      exit 1 if File.size(counter) == 1
      File.binwrite(ARGV[1][3..], 'x' * ARGV[3][6..].to_i)
    RUBY
    waits = []
    start_iso_worker({}, waits)
    assert_equal 'completed', @station.journal.jobs.first[:state]
    assert_equal 'aa', File.read(@target.sub('.iso','.attempts'))
    assert_equal [['Starting', 10], ['Retry 1 of 1', 5]], waits
    sleep 0.1
    assert_equal 1, @station.journal.jobs.size
    disc[:id] = 2
    wait_for { @station.journal.jobs.size == 2 }
    assert_equal 'completed', @station.journal.jobs.first[:state]
    assert_equal @target.sub('.iso', ' (2).iso'), @station.journal.jobs.first[:path]
  end

  def test_release_validation
    digest = 'sha256:' + 'd' * 64
    data = { 'tag_name'=>'v99.0.0', 'assets'=>[{ 'name'=>'RipStation.zip','digest'=>digest }] }
    assert Release.parse(data)[:newer]
    assert_raises(Problem) { Release.parse(data.merge('assets'=>[])) }
    assert_raises(Problem) { Release.parse(data.merge('tag_name'=>'../latest')) }
    refute Release.parse(data.merge('tag_name'=>"v#{VERSION}", 'assets'=>[]))[:newer]
    refute Release.parse(data.merge('tag_name'=>'v0.0.0', 'assets'=>[]))[:newer]
  end

  def test_http_and_guards
    @station = Station.new(@dir, Demo.new, {}, interval: 0.05)
    @web = Web.new(@station, port: 0, home: @dir)
    @thread = Thread.new { @web.start }
    http = AdminClient.setup(@web)
    assert_includes http.get('/').body, 'RipStation'
    status = JSON.parse(http.get('/api/status').body)
    assert_equal ['RipStation', VERSION, 'ALFA'], status.values_at('product', 'version', 'stage')
    assert_equal 3, status['drives'].size
    usage = http.get('/api/usage', 'X-Forwarded-For'=>'192.168.1.1')
    assert_equal '200', usage.code
    assert_equal 'no-store', usage['cache-control']
    assert_equal Demo::USAGE, JSON.parse(usage.body, symbolize_names: true)
    assert_equal '403', http.get('/api/usage', 'Host'=>'unknown.example').code
    picker = http.get('/api/processes', 'X-Forwarded-For'=>'192.168.1.1')
    assert_equal '200', picker.code
    assert_equal 'no-store', picker['cache-control']
    assert_equal Demo::PROCESSES, JSON.parse(picker.body)
    assert_empty JSON.parse(http.get('/api/status').body)['processes']
    assert_equal '404', http.get('/config/settings.json').code
    assert_equal '403', http.get('/api/status', 'Host'=>'unknown.example').code
    headers = {'Content-Type'=>'application/json','X-RipStation'=>'1'}
    body = JSON.generate(action:'pause')
    assert_equal '403', http.post('/api/action', body, {'Content-Type'=>'application/json'}).code
    assert_equal '200', http.post('/api/action', body, headers).code
    assert @station.snapshot[:paused]
    assert_equal '422', http.post('/api/action', '{"action":"shutdown"}', headers).code
    assert_equal '422', http.post('/api/settings', '{"power":true}', headers.merge('X-Forwarded-For'=>'192.168.1.1')).code
    assert_equal '200', http.post('/api/settings', JSON.generate(@station.settings.current.merge('format'=>'mp3')), headers).code
    assert_equal 'mp3', Settings.new(@dir).current['format']
  end
end
