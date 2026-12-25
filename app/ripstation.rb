# frozen_string_literal: true

require_relative 'runtime_log'
ENV['RACK_ENV'] = 'production'
demo = ARGV.include?('--demo')
logs = File.expand_path('../logs', __dir__) if ENV['RIPSTATION_LAUNCHED'] == '1' && !demo
console = RipStation::RuntimeLog::Console.new
$stderr = RipStation::RuntimeLog.new(logs && File.join(logs, 'startup.log'), $stderr, console: console, channel: 'stderr')
$stdout = RipStation::RuntimeLog.new(logs && File.join(logs, 'stdout.log'), $stdout, console: console)

require_relative 'web'
include RipStation

abort 'Use --demo on non-Windows systems.' unless demo || Gem.win_platform?
require_relative 'windows' unless demo
home = demo ? File.join(ROOT, 'demo') : ROOT
FileUtils.mkdir_p(File.join(home, 'tmp'))
lock = File.open(File.join(home, 'tmp', 'running.lock'), 'a')
abort 'RipStation already running' unless lock.flock(File::LOCK_EX | File::LOCK_NB)
device = demo ? Demo.new : Windows.new
tools = demo && !Gem.win_platform? ? TOOLS.merge(ffmpeg: 'ffmpeg') : TOOLS
station = Station.new(home, device, tools, interval: demo ? 0.5 : 2, autostart: false, repair_tools: !demo)
if (resume = ENV.delete('RIPSTATION_UPDATE_RESUME'))
  station.resume_after_update(JSON.parse(resume))
end
port = demo ? Integer(ENV.fetch('PORT', '3000')) : station.settings.current['port']
web = Web.new(station, port: port, home: home, console: console)
%w[INT TERM].each { |sig| Signal.trap(sig) { web.shutdown } }
warn "#{PRODUCT_NAME} #{VERSION} #{RELEASE_STAGE} listening on port #{web.port} with Puma #{Puma::Const::PUMA_VERSION}"
# Bind first so a port conflict cannot start unmonitored copy jobs.
listener = File.join(home, 'tmp', 'listener.port')
begin
  File.write(listener, web.port.to_s)
  station.start
  web.start
ensure
  FileUtils.rm_f(listener)
end
exit web.exit_code
