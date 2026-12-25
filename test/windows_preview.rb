# frozen_string_literal: true

require 'timeout'
require_relative '../app/web'
require_relative '../app/windows'
require_relative '../app/windows_gpu'
require_relative '../app/windows_processes'
require_relative 'video_disc_fixture'
require_relative 'startup_scripts_fixture'

include RipStation

context = WindowsProcesses.power_context
raise "Missing power diagnostics · #{context}" unless context.match?(/Windows session \d+ · SeShutdownPrivilege (present|missing)/)

VideoDiscFixture.check_playlist_review

# The live service can be unavailable. The filtering, year and naming
# assertions use deterministic fixtures in the Ruby suite.
begin
  movies = Movies.new(ARGV.fetch(0))
  matches = movies.imdb_choices('Sita Sings the Blues (2008)')
  key = matches.first&.dig(:poster)
  image = movies.poster(key) if key
  preview = image&.start_with?("\xff\xd8\xff".b, "\x89PNG\r\n\x1a\n".b)
  puts "::notice::IMDb sample lookup returned #{matches.size} film(s). Poster #{preview ? 'loaded' : 'unavailable'}."
rescue StandardError => e
  puts "::notice::Optional live IMDb check unavailable (#{e.class})."
end

# Use an isolated copy beside the staged Ruby DLL. Only this fixture can be
# closed. Its process ID and start time are both checked before termination.
driver = WindowsProcesses.new
images = driver.snapshot
raise 'Running Ruby absent' unless images.values.flatten(1).any? { |pid, _| pid == Process.pid }
raise 'Unexpected process path' unless images.keys.all? { |path| ProcessConfig.executable?(path) }
bin = File.dirname(RbConfig.ruby)
name = "Sample Helper #{SecureRandom.hex(5)}"
fixture = File.join(bin, name + '.exe').tr('/', '\\')
script = File.join(bin, name + '.rb')
ready = script + '.txt'
FileUtils.cp(RbConfig.ruby, fixture)
File.write(script, "File.write(__FILE__ + '.txt', ARGV.fetch(0))\nsleep 30\n")
find_helper = -> { driver.snapshot.find { |path, _| path.casecmp?(fixture) }&.last || [] }
begin
  pid = driver.launch(fixture, %Q(--disable-gems "#{File.basename(script)}" "A & B"))
  Timeout.timeout(10) { sleep 0.1 until File.file?(ready) && File.read(ready) == 'A & B' }
  ids = find_helper.call
  raise 'Unexpected helper instances' unless ids.map(&:first) == [pid]
  driver.close(fixture, [[pid, ids.first.last + 1]], force: true)
  raise 'Wrong process instance stopped' unless find_helper.call == ids
  driver.close(fixture, ids, force: false)
  sleep ProcessMonitor::INTERVAL
  driver.close(fixture, ids, force: true)
  Timeout.timeout(5) { sleep 0.1 until find_helper.call.empty? }
ensure
  driver.close(fixture, find_helper.call, force: true)
  FileUtils.rm_f([fixture, script, ready])
end
puts 'Windows process paths, literal arguments, close and stop OK'

adapter_type = WindowsGpu::AdapterType
raise 'Dropped a hardware GPU' unless [1, 3].all? { |flags| adapter_type.render_device?(flags) }
raise 'Counted a display or software adapter as a GPU' if [0, 2, 5, 0x43].any? { |flags| adapter_type.render_device?(flags) }
gpu = WindowsGpu.new
gpu.engines
raise 'Invalid Windows GPU adapter data' unless gpu.adapters.is_a?(Hash)
usage = SystemUsage.new(Windows, gpu: gpu)
raise 'Missing physical memory reading' unless usage.sample[:ram_total]&.positive?
sleep 0.5
sample = usage.sample
raise 'Invalid Windows CPU usage' unless sample[:cpu_percent]&.between?(0, 100)
raise 'Invalid Windows RAM usage' unless sample[:ram_percent]&.between?(0, 100) &&
                                        sample[:ram_used].between?(0, sample[:ram_total])
usage.close
raise 'Invalid Windows GPU data' unless sample[:gpus].all? { |g| g[:name].is_a?(String) &&
  (g[:percent].nil? || g[:percent].between?(0, 100)) }
puts "Windows CPU, memory and GPU checks OK (#{sample[:gpus].size} graphics adapters)"

# Query the job from a real child before running any encode. This exercises
# the same launcher even on Windows runners without a physical GPU.
Dir.mktmpdir('Encoder memory ') do |dir|
  fixture = File.join(dir, 'check limit.rb')
  File.write(fixture, <<~'RUBY')
    require 'ffi'
    module Job
      extend FFI::Library
      ffi_lib 'kernel32'
      attach_function :query, :QueryInformationJobObject, %i[intptr_t uint pointer uint pointer], :int
    end
    limits = FFI::MemoryPointer.new(:char, 144)
    abort 'Cannot query encoder job' if Job.query(0, 9, limits, limits.size, nil).zero?
    abort 'Missing per-process limit' unless limits.get_uint(16).allbits?(0x2100)
    abort 'Wrong memory limit' unless limits.get_uint64(112) == 8 * 1024**3
    sleep 5.3
    puts 'limit verified'
  RUBY
  cfg = DEFAULTS.merge('bd3d_encoder' => 'qsv')
  task = Task.new({}, {}, cfg, -> { false }, ->(_) {})
  output = task.execute([RbConfig.ruby, fixture], dir, stereo: true, quiet: true, &:bytesize)
  raise output unless output.include?('limit verified') && output.scan(/Private commit .*Available RAM \d+ MiB/).size >= 2
  puts 'Child process confirmed the 8 GB job limit and periodic memory logging'
end

# Exercise the real decision logic with deterministic driver responses.
class Probe < RipStation::Windows
  attr_accessor :error, :bus, :connected, :counter, :length
  attr_reader :toc_reads

  def optical?(_letter) = @connected
  def available = ['X']
  def device(_letter) = yield(123)
  def iso_dependency?(_handle) = false
  def volume_info(_root) = ['Sample', 123]
  def video_kind(*) = 'bluray_3d'

  def ioctl(_handle, code, *)
    case code
    when 0x2d1400 then [("\0" * 28) + [bus].pack('V'), nil]
    when 0x2d0800, 0x2d4800 then [counter, error]
    when 0x24000
      @toc_reads = @toc_reads.to_i + 1
      [nil, 0]
    when 0x7405c then [length && [length].pack('Q<'), nil]
    when 0x2d4808 then raise 'Unexpected eject'
    else [nil, 0]
    end
  end
end

probe = Probe.new
probe.connected = true
probe.bus = 11
[0, 21, 1112].each do |code|
  probe.error = code
  raise 'Empty drive misidentified' if probe.probe('X').last
end
probe.error = 5
begin
  probe.probe('X')
  raise 'Real driver error hidden'
rescue Problem => e
  raise unless e.message.include?('Windows 5')
end
probe.error = nil
probe.counter = [0].pack('V')
probe.length = 2048
before = probe.toc_reads
_, disc, pending = probe.probe('X') { false }
raise 'TOC read during spin-up' unless pending == probe.counter && disc.nil? && before == probe.toc_reads
_, disc = probe.probe('X') { |counter| counter == pending }
raise 'Missing disc after spin-up' unless disc[:size] == 2048 && probe.toc_reads == before + 1
raise 'Regular identity check deferred' unless probe.probe('X').last[:id] == disc[:id]
probe = Probe.new
probe.connected = true
probe.bus = 11
probe.error = 50
probe.length = 4096
_, disc, pending = probe.probe('X') { false }
raise 'No spin-up without a media counter' if disc || pending.nil?
_, disc = probe.probe('X') { |token| token == pending }
raise 'Drive without a media counter not ready' unless disc[:size] == 4096
probe = Probe.new
probe.connected = true
probe.bus = 15
probe.error = 0
raise 'ISO not listed' unless probe.mounted_drives == ['X']
probe.counter = [1].pack('V')
raise 'Mounted video not detected' unless probe.probe('X') { raise 'Virtual drive spin-up' }.last.fetch(:mounted)
begin
  probe.eject('X')
  raise 'ISO ejected'
rescue Problem => e
  raise unless e.message.include?('Unmount')
end
probe.connected = false
raise 'Stale ISO' if probe.probe('X').last
puts 'Empty drive, error reporting and simulated ISO mount OK'

# The fake drive records the Win32 calls without accessing any media.
speeds = []
streams = []
reads = []
probe.define_singleton_method(:ioctl) do |_handle, code, size, request|
  case code
  when 0x24060
    raise 'Unexpected speed output' unless size.zero?
    case request.bytesize
    when 12 then speeds << request.unpack('VvvV')
    when 36 then streams << request.unpack('V8C4')
    else raise 'Unexpected speed command length'
    end
    [nil, nil]
  when 0x2403e
    reads << request.unpack('Q<VV')
    ["\0".b * size, nil]
  else raise 'Unexpected audio command'
  end
end
probe.audio_speed('X', 0)
probe.audio_speed('X', 4)
raise 'Invalid CD speed request' unless speeds == [[0, 65535, 65535, 0], [0, 706, 65535, 0]]
control = AudioSpeed.new(probe, 'X', 'streaming')
control.request(0)
control.request(4)
control.restore
raise 'Invalid streaming speed request' unless streams == [
  [1, 65535, 1000, 65535, 1000, 0, 0x7fff_ffff, 0, 0, 0, 0, 0],
  [1, 706, 1000, 65535, 1000, 0, 0x7fff_ffff, 0, 0, 0, 0, 0],
  [1, 65535, 1000, 65535, 1000, 0, 0x7fff_ffff, 0, 1, 0, 0, 0]
]
probe.bluray_speed("X", true)
probe.bluray_speed("X", false)
raise "Invalid Blu-ray speed" unless streams.last(2).map { |cmd| cmd.values_at(1, 2, 8) } == [[4500, 1000, 0], [65535, 1000, 1]]
probe.refresh_audio_cache('X', 150, 40_000) {}
raise 'Missing cache read' if reads.empty?
valid = reads.all? do |offset, count, mode|
  offset >= 150 * 2048 && offset + count * 2048 <= 40_150 * 2048 && mode == 2 && count.between?(1, 16)
end
raise 'Invalid CD-DA range' unless valid
puts 'Windows CD-DA speed and cache requests OK'

stage = File.expand_path(ARGV.fetch(0))
Dir.mktmpdir('Startup scripts ', stage) { |home| StartupScriptsFixture.check(home) }
puts 'Windows startup script order and failure handling OK'
tools = TOOLS.transform_values { |p| p.sub(ROOT) { stage } }
journal = Journal.new(stage, Settings.new(stage))
repairs = ToolRepair.new(stage, tools, journal)
repairs.retry_tool('mvc')
Timeout.timeout(240) { sleep 0.1 while repairs.status[:mvc] == 'repairing' }
raise journal.recent.map { |e| e[:message] }.join(' / ') unless repairs.status[:mvc] == 'installed'
puts 'Verified MVCSource repair from the station process'
repairs.retry_tool('mkvmerge')
Timeout.timeout(240) { sleep 0.1 while repairs.status[:mkvmerge] == 'repairing' }
raise journal.recent.map { |e| e[:message] }.join(' / ') unless repairs.status[:mkvmerge] == 'installed'
puts 'Verified MKVToolNix repair from the station process'
Dir.mktmpdir("Direct MKV ", stage) { |root| VideoDiscFixture.check_direct(tools, root) }
Dir.mktmpdir('UHD segments ', stage) do |root|
  VideoDiscFixture.check_staging(tools, root)
  task = Task.new(tools, {}, DEFAULTS, -> { false }, ->(msg) { puts msg })
  unknown = task.identify_dolby_input(root, File.join(root, 'sample.bin'))
  raise 'Unrecognized input reported as a playlist' unless unknown.dig('container', 'recognized') == false
  puts 'FFmpeg segment boundaries and mkvmerge identification OK'
end
system_info = SystemInfo.read(VERSION, Time.now.iso8601)
raise 'Windows edition or build unavailable' unless system_info.dig(:windows, :name)&.include?('Windows') &&
                                                  system_info.dig(:windows, :build).to_s.match?(/\A\d+/)
expected = %i[dd cue ffmpeg ffprobe mkvmerge mvc avisynth]
Timeout.timeout(30) { sleep 0.1 until (expected - repairs.versions.keys).empty? }
versions = repairs.versions
expected.each do |key|
  raise "Missing installed version for #{key}" unless versions[key].to_s.match?(/\d+\.\d+/)
end
puts "System and tool versions OK · #{system_info[:windows]} · #{versions}"
Dir.mktmpdir('Remembered session ', stage) do |dir|
  FileUtils.mkdir_p(File.join(dir, 'config'))
  admin = Admin.new(dir)
  token = admin.login(SecureRandom.hex(16), setup: true, local: true, peer: '127.0.0.1', remember: true)
  restarted = Admin.new(dir)
  raise 'Lost remembered session on restart' unless restarted.authenticated?(token)
  restarted.logout(token)
  raise 'Sign-out did not persist' if Admin.new(dir).authenticated?(token)
end
puts 'Remembered session and sign-out OK'

Dir.mktmpdir('Audio comparison ', stage) do |dir|
  test = AudioComparison.new(tools.fetch(:ffmpeg), dir)
  AudioEncoding::FORMATS.each do |id, spec|
    result = test.run('format' => id, 'audio_options' => AudioEncoding::DEFAULTS)
    raise "Unexpected #{id} round trip" unless result[:exact] == spec[:lossless]
    raise 'Incomplete reference audio' unless result[:frames] == 220_500 && result[:windows] == 50
    raise "Unexpected #{id} difference" unless result[:silent] == spec[:lossless]
    correction = result[:reference] - result[:decoded]
    raise "Unexpected #{id} level match" unless (result[:gain_db] - correction).abs <= 0.001
    raise 'Missing spectrum' unless result[:original].size == 361 && result[:difference].size == 361
    expected_delay = id == 'opus' ? 147 : 0
    raise "Unexpected #{id} delay" unless result[:delay] == expected_delay
    puts "#{result[:name]} · #{result[:settings]} · #{result[:exact] ? 'bit-exact' : result[:avg]} OK"
  end
  raise 'Test files left behind' unless Dir.empty?(File.join(dir, 'tmp'))
end
Dir.mktmpdir('Work folders ', stage) do |dir|
  journal = Journal.new(dir, Settings.new(dir))
  target = File.join(dir, 'Rips', 'Y')
  outside = File.join(dir, 'Outside')
  work = 'Video-Y-0123456789ab.partial'
  [target, outside].each { |base| FileUtils.mkdir_p(File.join(base, work)) }
  junction = File.join(dir, 'Rips', 'Z')
  system('cmd.exe', '/d', '/c', 'mklink', '/J', junction.tr('/', '\\'), outside.tr('/', '\\'), exception: true)
  begin
    pattern = File.join(dir, 'Rips', '{DRIVE}').tr('/', '\\')
    WorkFolders.new(journal) { false }.clean('dvd_video_mkv' => pattern)
    raise 'Empty work directory survived' if File.exist?(File.join(target, work))
    raise 'Cleanup followed a junction' unless Dir.exist?(File.join(outside, work))
    iso = File.join(target, 'Sample 3D.iso')
    File.write(iso, 'sample')
    File.write(File.join(outside, 'Outside.iso'), 'outside')
    found = Windows.new.scan_isos(File.join(dir, 'Rips'), true, 10)
    raise 'Unexpected ISO folder scan' unless found == [iso.tr('/', '\\')]
  ensure
    Dir.rmdir(junction)
  end
end
puts 'Windows work directory cleanup and junction check OK'

Dir.mktmpdir('Output folder ', stage) do |dir|
  station = Station.new(dir, Object.new, {}, autostart: false)
  iso = File.join(dir, 'Test.iso')
  station.change_jobs('action' => 'add', 'paths' => [iso, iso], 'options' => { 'mode' => 'sbs' })
  station.change_jobs('action' => 'remove', 'id' => station.jobs[:jobs].first[:id])
  queue = IsoQueue.new(dir, station.settings, station.journal)
  raise 'Lost ISO jobs' unless queue.jobs.size == 1 && queue.jobs.first[:source] == iso.tr('/', '\\')
  source = File.join(dir, 'Original')
  Dir.mkdir(source)
  Dir.mkdir(File.join(dir, 'Kino - Öl (2024)'))
  File.write(File.join(source, 'Title.mkv'), 'movie')
  id = SecureRandom.hex(12)
  station.journal.finish(time: Time.now.iso8601, drive: 'Y', kind: 'dvd_video', label: 'Original',
                         state: 'completed', message: 'Test', duration: 0.1, path: source, job_id: id, suffix: '')
  result = station.rename(id, 'Kino: Öl (2024) - IMDb', preview: false)
  raise 'Unsafe name or collision' unless result[:name] == 'Kino - Öl (2024) (2)'
  actual = station.journal.jobs.first[:path]
  raise 'Missing renamed output' unless File.read(File.join(actual, 'Title.mkv')) == 'movie'
  raise 'Existing output changed' unless Dir.empty?(File.join(dir, 'Kino - Öl (2024)'))
  station.stop
end
puts 'Windows folder rename and Unicode naming OK'

# Hold an actual directory handle without FILE_SHARE_DELETE until the
# first move fails. A retry must reuse the encoded folder after release.
Dir.mktmpdir('Album move ', stage) do |dir|
  tracks = File.join(dir, 'Audio-Z-123456789abc.partial', 'tracks')
  FileUtils.mkdir_p(tracks)
  song = '01 - Künstler - Lied.wav'
  File.write(File.join(tracks, song), 'encoded')
  wide = FFI::MemoryPointer.from_string((tracks.tr('/', '\\') + "\0").encode('UTF-16LE').b)
  handle = Windows.open_device(wide, 0x80000000, 3, nil, 3, 0x02000000, nil)
  raise 'Failed to lock the tracks folder' if handle == -1
  begin
    waits = []
    task = Task.new({}, { kind: 'audio' }, DEFAULTS, -> { false }, ->(msg) { puts msg }) { |_| }
    task.instance_variable_set(:@audio_report, AudioReport.new('Z', true))
    task.define_singleton_method(:wait_with_cancel) do |seconds|
      waits << seconds
      Windows.close_device(handle)
      handle = nil
    end
    target = File.join(dir, 'Finished album')
    result = task.finish_album(tracks, target, 7, 1)
    raise 'Windows album move retry failed' unless waits == [5] && result[:state] == 'completed'
    raise 'Missing finished track' unless File.read(File.join(target, song)) == 'encoded'
  ensure
    Windows.close_device(handle) if handle
  end
end
puts 'Windows locked folder and album move retry OK'

# A hosted runner may have no video hardware. Require all encoder names
# in the shipped build and a successful CPU open at both output widths.
encoders, status = Open3.capture2e(tools[:ffmpeg], '-hide_banner', '-encoders')
raise 'Cannot list FFmpeg encoders' unless status.success?
BD3D::ENCODERS.keys.product(%w[h264 h265], %w[half full]).each do |encoder, codec, layout|
  cfg = DEFAULTS.merge('bd3d_encoder' => encoder, 'bd3d_codec' => codec, 'sbs' => layout)
  cfg['bd3d_qsv_compat'] = true if encoder == 'qsv' && codec == 'h265'
  args = BD3D.video_args(cfg)
  name = args.fetch(args.index('-c:v') + 1)
  raise "Missing FFmpeg encoder #{name}" unless encoders.split.include?(name)
  begin
    EncoderProbe.check!(tools[:ffmpeg], cfg)
    puts "Encoder ready · #{BD3D.profile(cfg)}"
  rescue EncoderError => e
    raise if encoder == 'cpu' || e.message.match?(/Unrecognized option|Option .* not found|Unknown encoder/i)
    puts "Hardware unavailable on this runner · #{name} · #{layout} SBS · #{e.message}"
  end
end

Dir.mktmpdir('3D preview ', stage) do |dir|
  FileUtils.copy_file(tools[:mvc], File.join(dir, 'libavsmvc.dll'))
  File.binwrite(File.join(dir, 'base.264'), File.binread(File.join(stage, 'mvc_base.264')) * 8)
  File.binwrite(File.join(dir, 'dep.mvc'), File.binread(File.join(stage, 'mvc_dependent.mvc')) * 8)
  Dir.mktmpdir("regions-") { |root| VideoDiscFixture.check_packet_retry(tools[:ffmpeg], root) }
  Dir.mktmpdir('resume-') { |root| VideoDiscFixture.check_resume(tools, root) }
  Dir.mktmpdir('packet-recovery-') { |root| VideoDiscFixture.check_recovery(tools, root) }
  SparsePGS.build(tools[:ffmpeg], File.join(dir, 'audio.m2ts'), seconds: 3, size: '640x480')
  Dir.mktmpdir('2D video ', stage) do |root|
    copy, = VideoDiscFixture.run(tools, root, File.join(dir, 'audio.m2ts'))
    puts '2D lossless video frames and compressed MKV with audio, PGS and chapters OK'
    staged = File.join(root, 'test reorder.partial')
    FileUtils.copy_file(copy, staged)
    log = JobLog.new(root, "Y-#{'a' * 24}")
    worker = Task.new(tools, {}, DEFAULTS, -> { false }, ->(msg) { puts msg }, job_log: log)
    worker.reorder_video(root, staged, '00003.mpls', ->(*) {})
    hashes = [copy, staged].map { |path| VideoDiscFixture.stream_hashes(tools[:ffmpeg], path) }
    raise 'MKV reorder changed a stream' unless hashes.uniq.one? && !log.timestamp_jump
    raise 'MKV reorder lost chapters' unless worker.video_info(root, ['-i', staged])['chapters'].size == 2
    puts 'Windows MKV packet reorder preserved all eight streams and both chapters'
  end
  begin
    # Exercise the unattended encoder on Windows with two play items. Use
    # only fixture streams and verify the resulting Matroska tracks and marks.
    2.times do |index|
      %w[base.264 dep.mvc audio.m2ts].each do |src|
        FileUtils.copy_file(File.join(dir, src), File.join(dir, "#{index}#{File.extname(src)}"))
      end
    end
    task = Task.new(tools, {}, DEFAULTS, -> { false }, ->(msg) { puts msg }) { |_| }
    info = task.stereo_info(dir, '0.m2ts')
    video = info.fetch('streams').find { |stream| stream['codec_type'] == 'video' }
    start = (Float(video.fetch('start_time')) * BlurayIndex::CLOCK).round
    parts = [[start, start + 3 * BlurayIndex::CLOCK, start]] * 2
    languages = SparsePGS::LANGUAGES
    short = BlurayIndex::Plan.new('test', false, [24, 1], [], 3, [0], languages, parts.take(1))
    job_log = JobLog.new(dir, "F-#{'a' * 24}")
    %w[h264 h265].each do |codec|
      cfg = DEFAULTS.merge('bd3d_codec' => codec, 'sbs' => codec == 'h264' ? 'half' : 'full')
      test = Task.new(tools, {}, cfg, -> { false }, ->(msg) { puts msg }, job_log: job_log) { |_| }
      test.encode_title(dir, short, File.join(dir, "#{codec}.partial"), ->(*) {}, limit: 60)
      puts "AviSynth+ and MVCSource OK with #{BD3D.profile(cfg)}"
    end
    text = JobLog.tail(JobLog.paths(dir, 'F'))
    raise 'Missing FFmpeg job details' unless text.include?('out_time=') && text.scan('FFmpeg exit 0').size == 2
    puts 'Two Windows FFmpeg runs recorded in the same drive and job log'
    full = BlurayIndex::Plan.new('test', false, [24, 1], [], 6, [0, 135_000], languages, parts)
    suffix = BD3D.suffix(DEFAULTS)
    task.encode_title(dir, full, File.join(dir, "title_t00#{suffix}.mkv"), ->(*) {})
    Output.name_titles(dir, 'Sample (2024)', tag: suffix)
    saved = task.stereo_info(dir, 'Sample (2024)_t00.3D.HSBS.mkv')
    codecs = ['h264', *(['ac3'] * 4), *(['hdmv_pgs_subtitle'] * 3)]
    raise 'Unexpected tracks' unless saved.fetch('streams').map { |s| s['codec_name'] } == codecs
    raise 'Missing chapters' unless saved.fetch('chapters').size == 2
    puts 'Unattended stereo encode, packet order, four audio tracks, three PGS tracks, chapters and naming OK'
  rescue StandardError => e
    puts "::error::Unattended 3D test failed. #{e.message.lines.join(' ')}"
    raise
  end
end
