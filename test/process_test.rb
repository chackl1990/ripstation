# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../app/web'
require_relative 'admin_client'

class ProcessTest < Minitest::Test
  include RipStation
  PATH = 'C:\Program Files\Example Helper\Player.exe'
  OTHER = 'D:\Test\Player.exe'
  ARGS = '--title "Example & Tools"'

  class Driver
    attr_accessor :images, :fail_start
    attr_reader :starts, :stops

    def initialize
      @images, @starts, @stops = {}, [], []
    end

    def snapshot
      @images || raise(RipStation::Problem, 'Cannot enumerate')
    end

    def launch(path, args)
      @starts << [path, args]
      raise RipStation::Problem, 'Program not found' if @fail_start
    end

    def close(path, targets, force:)
      @stops << [path, targets, force]
    end
  end

  def setup
    @dir = Dir.mktmpdir
    @driver = Driver.new
    @entry = ProcessConfig.entry(PATH).merge('arguments' => ARGS)
    @warnings = []
    @monitor = ProcessMonitor.new(@driver) { |warning| @warnings << warning }
    @time = 0
    now = -> { @time }
    @monitor.define_singleton_method(:clock) { now.call }
  end

  def teardown
    @web&.shutdown
    @thread&.join
    @station&.stop
    FileUtils.remove_entry(@dir)
  end

  def tick(seconds, entry = @entry)
    @time += seconds
    @monitor.check([entry])
    @monitor.status([entry]).first
  end

  def test_local_paths_and_exact_boolean_settings
    assert_equal PATH, ProcessConfig.normalize([@entry.merge('path' => PATH.tr('\\', '/'))]).first['path']
    assert_raises(Problem) { ProcessConfig.normalize([@entry, @entry.merge('path' => PATH.upcase)]) }
    [nil, '', '.exe', 'play.exe', 'C:run.exe', 'C:\a\..\run.exe', 'C:\.\run.exe',
     '\\\\server\share\run.exe', 'C:\a.exe /c', 'C:\a:tool.exe', 'C:\tool.bat', 'C:\tool".exe',
     'C:\a.exe | b.exe', "C:\\nul.exe", "C:\\bad\n.exe"].each do |path|
      assert_raises(Problem, path.inspect) { ProcessConfig.normalize([@entry.merge('path' => path)]) }
    end
    [{ 'enabled' => 1 }, { 'on' => 'yes' }, { 'pid' => 1 }, { 'arguments' => ["x"] },
     { 'arguments' => "ok\nbad" }, { 'arguments' => "bad\0" }].each do |change|
      assert_raises(Problem) { ProcessConfig.normalize([@entry.merge(change)]) }
    end
  end

  def test_full_path_not_name_and_no_action_on_unavailable_snapshot
    @driver.images = { PATH.upcase => [[123, 1]], PATH => [[234, 2]], OTHER => [[345, 3]] }
    assert_equal 2, @monitor.paths.size
    assert tick(0)[:running]
    assert_empty @driver.starts
    @driver.images = nil
    assert_nil tick(5)[:running]
    assert_empty @driver.starts
    @driver.images = { OTHER => [[345, 3]] }
    refute tick(5)[:running]
    assert_equal [[PATH, ARGS]], @driver.starts
    assert_match(/while the rip continues/, @warnings.first)
    @driver.images[PATH] = [[456, 4]]
    assert tick(5)[:running]
    @driver.images.delete(PATH)
    tick(5)
    assert_equal 2, @driver.starts.size
    assert_equal 2, @warnings.size
  end

  def test_three_attempts_and_cooldown_for_missing_or_short_lived_program
    @driver.fail_start = true
    assert_includes tick(0)[:message], 'Program not found'
    tick(4)
    assert_equal 1, @driver.starts.length
    tick(1)
    assert_equal 2, @driver.starts.length
    assert_includes tick(5)[:message], '60s'
    tick(59)
    assert_equal 3, @driver.starts.length
    @driver.fail_start = false
    tick(1)
    tick(5)
    tick(5)
    tick(59)
    assert_equal 6, @driver.starts.length
    assert_equal 1, @warnings.length
    @driver.images = { PATH => [[1, 2]] }
    assert tick(1)[:running]
    @driver.images.clear
    tick(5)
    assert_equal 7, @driver.starts.length
  end

  def test_off_and_disable_close_only_matching_instances_after_grace_period
    @driver.images = { PATH => [[1, 10], [2, 20]], OTHER => [[3, 30]] }
    tick(0)
    off = @entry.merge('on' => false)
    refute tick(1, off)[:on]
    assert_equal [[PATH, [[1, 10], [2, 20]], false]], @driver.stops
    @driver.images[PATH] = [[1, 10], [2, 99]]
    tick(4, off)
    assert_equal 1, @driver.stops.length
    tick(1, off)
    assert_equal [PATH, [[1, 10]], true], @driver.stops.last
    @driver.images.clear
    tick(10, off)
    assert_empty @driver.starts
    @driver.images[PATH] = [[4, 40]]
    tick(0)
    disabled = @entry.merge('enabled' => false)
    assert_nil tick(0, disabled)
    assert_equal [PATH, [[4, 40]], false], @driver.stops.last
    @driver.images.clear
    assert_nil tick(5, disabled)
    assert_equal 3, @driver.stops.size
    assert_empty @driver.starts
  end

  def test_switching_back_on_cancels_pending_forced_stop
    @driver.images = { PATH => [[1, 1]] }
    tick(0)
    tick(1, @entry.merge('on' => false))
    tick(1)
    tick(5)
    assert_equal [[PATH, [[1, 1]], false]], @driver.stops
    assert_empty @driver.starts
  end

  def test_admin_can_save_from_lan_and_switch_without_stale_settings_reverting_it
    @station = Station.new(@dir, Demo.new, {}, autostart: false, process_driver: @driver)
    @web = Web.new(@station, port: 0, home: @dir)
    @thread = Thread.new { @web.start }
    http = AdminClient.setup(@web)
    headers = { 'X-RipStation' => '1', 'Content-Type' => 'application/json', 'X-Forwarded-For' => '192.168.1.4' }
    cfg = @station.settings.current.merge('monitored_processes' => [@entry], 'drives' => [])
    save = -> { http.post('/api/settings', JSON.generate(cfg), headers) }
    switch = ->(**data) { http.post('/api/process', JSON.generate(data), headers) }
    assert_equal '200', save.call.code
    assert_equal '422', switch.call(path: OTHER, on: false).code
    assert_equal '422', switch.call(path: PATH, on: 0).code
    assert_equal '422', switch.call(path: PATH, on: true, arguments: ARGS).code
    assert_equal '200', switch.call(path: PATH, on: false).code
    assert_equal '200', save.call.code
    assert_equal [@entry.merge('on' => false)], Settings.new(@dir).current['monitored_processes']
    saved = JSON.parse(@station.export_backup(history: false, logs: false))
    assert_equal false, saved.dig('settings', 'monitored_processes', 0, 'on')
    assert_equal '200', switch.call(path: PATH, on: true).code
    cfg['monitored_processes'] = [@entry.merge('enabled' => false)]
    assert_equal '200', save.call.code
    assert_empty JSON.parse(http.get('/api/status', headers).body)['processes']
    assert_equal '422', switch.call(path: PATH, on: true).code
    review = @station.preview_backup(saved, local: false)
    @station.restore_backup(review[:token], local: false)
    assert_equal [@entry.merge('on' => false)], @station.settings.current['monitored_processes']
    assert_empty @driver.starts
    assert_empty @driver.stops
  end

  def test_startup_warning_and_shutdown_leave_rips_and_programs_alone
    Settings.new(@dir).save('monitored_processes' => [@entry])
    @station = Station.new(@dir, Object.new, {}, autostart: false, process_driver: @driver)
    state = { letter: 'X', state: 'running' }
    @station.instance_variable_get(:@states)['X'] = state
    @station.programs.check([@entry])
    @station.programs.check([@entry])
    assert_equal 'running', state[:state]
    events = @station.journal.recent.select { |e| e[:level] == 'warning' }
    assert_equal ['X'], events.map { |e| e[:drive] }
    assert_equal [[PATH, ARGS]], @driver.starts
    @station.stop
    assert_empty @driver.stops
  end

  def test_worker_starts_immediately_and_wakes_on_settings_change
    @monitor.start([@entry])
    Timeout.timeout(2) { sleep 0.01 until @driver.starts.any? }
    @driver.images = { PATH => [[1, 4]] }
    @monitor.update([@entry.merge('enabled' => false)])
    Timeout.timeout(2) { sleep 0.01 until @driver.stops.any? }
    @monitor.stop
    assert_equal [[PATH, ARGS]], @driver.starts
    assert_equal [[PATH, [[1, 4]], false]], @driver.stops
  end
end
