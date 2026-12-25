# frozen_string_literal: true

# Run before replacing the installed runtime. No hardware and no NAS required.
require 'tmpdir'
require_relative '../app/web'
require_relative 'secret_client'
if Gem.win_platform?
  require_relative '../app/windows'
  require_relative '../app/windows_processes'
end

include RipStation
if ARGV[1] == 'ruby-only'
  raise 'RubyInstaller x64 required' unless RUBY_PLATFORM.start_with?('x64-mingw')
  packages = JSON.parse(File.read(File.join(__dir__, 'packages.json')))
  { 'puma' => Puma::Const::PUMA_VERSION, 'nio4r' => NIO::VERSION,
    'ffi' => Gem.loaded_specs.fetch('ffi').version }.each do |name, version|
    minimum = packages.fetch(name).fetch('url')[%r{/#{name}-(\d+\.\d+\.\d+)}, 1]
    raise "Missing or outdated #{name}" unless minimum && Gem::Version.new(version) >= Gem::Version.new(minimum)
  end
  raise 'Unexpected Windows I/O backend' unless NIO.engine == 'ruby'
  exit 0
end
stage = File.expand_path(ARGV.fetch(0))
tools = TOOLS.transform_values { |p| p.sub(ROOT) { stage } }
Dir.mktmpdir('RipStation check ', stage) do |tmp|
  Windows.new if Gem.win_platform?
  source = File.join(tmp, 'sample.dat')
  File.binwrite(source, Random.bytes(2048 * 533))
  disc = { kind: 'cd', label: 'Sample image', source: source, size: File.size(source) }
  cfg = DEFAULTS.merge('paths' => { 'cd' => tmp })
  if Gem.win_platform?
    destination = File.join(tmp, 'Local Rips', '{TYPE}')
    cfg = Settings.new(tmp).validate('paths' => { 'cd' => destination })
    Targets.test_write(destination, 'dvd')
    probe_dir = File.join(tmp, 'Local Rips', 'dvd')
    raise 'Local write test failed' unless Dir.exist?(probe_dir) && Dir.empty?(probe_dir)
    native = Task.new({}, disc.merge(label: 'Windows Reader'), cfg, -> { false }, ->(msg) { puts msg }) { |_| }.run
    raise 'Windows Reader byte comparison failed' unless FileUtils.compare_file(source, native[:path])
  end
  # Keep checking the optional reader even when it is not the default.
  cfg = cfg.merge('iso_reader' => 'dd')
  result = Task.new(tools, disc, cfg, -> { false }, ->(msg) { puts msg }) { |_| }.run
  raise 'dd byte comparison failed' unless FileUtils.compare_file(source, result[:path])
  # Exercise the NAS skip/seek path on a local file, including the final
  # non-MiB-aligned block. CI must never need an actual share.
  segments = Task.new(tools, disc.merge(label: 'Segments'), cfg, -> { false }, ->(msg) { puts msg },
                      same_disc: -> { true }, final_name: -> { 'Sample image.iso' }) { |_| }
  segments.define_singleton_method(:network_destination?) { true }
  segments.define_singleton_method(:network_image) { |target, size| super(target, size, chunk: Task::BLOCK) }
  copied = segments.run[:path]
  raise 'dd segment comparison failed' unless FileUtils.compare_file(source, copied)
  raise 'Duplicate name check failed' unless File.basename(copied) == 'Sample image (2).iso' && File.exist?(result[:path])
  # A clean EOF one sector before the declared end must preserve the bytes
  # dd actually read and record the size difference with default settings.
  shorter = disc.merge(label: 'Short image', size: disc[:size] + 2048)
  result = Task.new(tools, shorter, cfg, -> { false }, ->(msg) { puts msg }) { |_| }.run
  unless result[:size_warning] && result[:bytes] == disc[:size] && FileUtils.compare_file(source, result[:path])
    raise 'dd short image check failed'
  end
  if Gem.win_platform?
    processes = WindowsProcesses.new.snapshot
    raise 'Windows process list unavailable' unless processes.values.flatten(1).any? { |pid, _| pid == Process.pid }
  end

  # Include the log writer and transaction on real Windows file handles.
  sample = Station.new(File.join(tmp, 'Backup'), Object.new, {}, autostart: false)
  startup = File.join(sample.journal.folder, 'startup.log')
  writer = RuntimeLog.new(startup, $stderr)
  writer << "Startup\n"
  doc = JSON.parse(sample.export_backup(history: true, logs: true))
  doc['settings']['name'] = 'Test import'
  sample.delete_records('logs', 'all')
  raise 'Startup log still open' if File.exist?(startup)
  review = sample.preview_backup(doc, local: true)
  sample.restore_backup(review[:token], local: true)
  raise 'Import check failed' unless File.read(startup).include?('Startup') && sample.settings.current['name'] == 'Test import'
  sample.stop

  station = Station.new(tmp, Demo.new, tools, interval: 0.1)
  web = Web.new(station, port: 0, home: tmp)
  thread = Thread.new { web.start }
  begin
    http = Net::HTTP.new('127.0.0.1', web.port, nil)
    http.read_timeout = 5
    raise 'Unexpected public dashboard' unless http.get('/api/status').code == '401'
    post_headers = { 'Content-Type' => 'application/json', 'X-RipStation' => '1' }
    setup = SecretClient.seal(http, '/api/setup', JSON.generate(password: SecureRandom.hex(16)), post_headers)
    login = http.post('/api/setup', setup, post_headers)
    raise 'Admin setup failed' unless login.code == '200'
    headers = { 'Cookie' => login['Set-Cookie'].split(';').first }
    status = JSON.parse(http.get('/api/status', headers).body)
    system_info = JSON.parse(http.get('/api/system', headers).body)
    raise 'Unexpected Puma version' unless system_info['puma'] == Puma::Const::PUMA_VERSION
    raise 'HTTP status check failed' unless status['demo'] && status['drives'].size == 3
    unless status.values_at('product', 'version', 'stage') == [PRODUCT_NAME, VERSION, RELEASE_STAGE]
      raise 'Unexpected application name, version or release stage'
    end
    raise 'Missing dashboard' unless http.get('/', headers).body.include?('id="main"')
  ensure
    web.shutdown
    thread.join
  end
  puts 'RipStation runtime checks passed.'
end
