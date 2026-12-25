# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../app/web'
require_relative 'admin_client'

class UpdateTest < Minitest::Test
  include RipStation
  SHA = 'b' * 40
  DIGEST = Digest::SHA256.hexdigest('verified')
  NOW = Time.now

  class GitHub < RipStation::Release
    attr_accessor :responses, :downloaded
    attr_reader :calls

    def initialize(home)
      super
      @calls = []
      @downloaded = 'verified'
    end

    def get(path)
      @calls << path
      responses.fetch(path)
    end

    def download(_choice, zip)
      File.binwrite(zip, @downloaded)
    end
  end

  def release(tag, date, prerelease = false)
    { 'tag_name' => tag, 'published_at' => date, 'prerelease' => prerelease,
      'assets' => [{ 'name' => 'RipStation.zip', 'digest' => "sha256:#{DIGEST}" }] }
  end

  def setup
    @dir = Dir.mktmpdir
    @tmp = File.join(@dir, 'tmp')
    FileUtils.mkdir_p(@tmp)
    @request = File.join(@tmp, 'release.json')
    @device = Object.new
    @station = Station.new(@dir, @device, {}, interval: 0.02, autostart: false)
    @github = GitHub.new(@dir)
    latest = release('v8.1.0', '2026-02-01')
    @status = { 'context' => 'ripstation/main-zip', 'state' => 'success', 'creator' => { 'login' => 'github-actions[bot]' },
                'description' => "sha256:#{DIGEST}", 'target_url' => "#{Release::WEB}/actions/runs/38" }
    @run = { 'conclusion' => 'success', 'event' => 'push', 'head_branch' => 'main', 'head_sha' => SHA,
             'path' => '.github/workflows/test.yml' }
    @github.responses = {
      '/releases/latest' => latest,
      '/releases?per_page=100&page=1' => [
        latest, release('v8.2.0-rc.1', '2026-03-01', true), release('v8.2.0-rc.2', '2026-03-08', true),
        release('v9.0.0', '2026-04-01', true).merge('draft' => true), release('v0.0.0', '2025-01-01')
      ],
      '/git/ref/heads/main' => { 'object' => { 'sha' => SHA } },
      "/commits/#{SHA}/statuses?per_page=100" => [@status],
      '/actions/runs/38' => @run
    }
    @updates = Updates.new(@station, @dir, github: @github, launched: true)
  end

  def teardown
    @web&.shutdown
    @thread&.join
    @updates.stop
    @station.stop
    FileUtils.remove_entry(@dir)
  end

  def wait_for(&condition)
    Timeout.timeout(4) { sleep 0.01 until condition.call }
  end

  def select(source = 'release')
    @updates.check(source)
    @updates.stop
    @updates.details[:checks][source][:items].first.fetch(:token)
  end

  def test_release_channels_custom_downgrade_and_prerelease_backups
    assert_equal 'v8.1.0', @github.lookup('release').first[:ref]
    assert_equal 'v8.2.0-rc.2', @github.lookup('prerelease').first[:ref]
    all = @github.lookup('custom')
    assert_equal %w[v8.2.0-rc.2 v8.2.0-rc.1 v8.1.0 v0.0.0], all.map { |r| r[:ref] }
    assert all.last[:older]
    assert_raises(Problem) { @updates.check('https://example.invalid') }
    assert_raises(Problem) { @updates.prepare('v8.1.0') }
    assert_raises(Problem) { @station.settings.save('update_source' => 'custom') }
    assert_raises(Problem) { @station.settings.save('update_mode' => 'install') }
    doc = JSON.parse(@station.export_backup(history: false, logs: false))
    doc['settings'].delete('update_source')
    doc['settings'].delete('update_mode')
    @station.settings.save('update_source' => 'main', 'update_mode' => 'off')
    restored = BackupFormat.validate(doc, @station.settings)
    assert_equal %w[main off], restored['settings'].values_at('update_source', 'update_mode')
    doc['version'] = '0.1.0-rc.2'
    assert_equal restored, BackupFormat.validate(doc, @station.settings)
  end

  def test_main_requires_successful_push_of_this_commit_with_authenticated_checksum
    assert_equal SHA, @github.lookup('main').first[:ref]
    { 'head_branch' => 'other', 'conclusion' => 'failure', 'event' => 'pull_request',
      'path' => 'other.yml', 'head_sha' => 'e' * 40 }.each do |key, wrong|
      previous = @run[key]
      @run[key] = wrong
      assert_raises(Problem) { @github.lookup('main') }
      @run[key] = previous
    end
    @status['creator']['login'] = 'another-user'
    assert_raises(Problem) { @github.lookup('main') }
    @github.responses["/commits/#{SHA}/statuses?per_page=100"].clear
    assert_raises(Problem) { @github.lookup('main') }
  end

  def test_startup_daily_notification_off_and_manual
    refute @updates.tick(NOW)
    @updates.stop
    assert_equal 'v8.1.0', @updates.summary[:available]
    refute @updates.tick(NOW + 86_399)
    assert_equal 1, @github.calls.size
    refute @updates.tick(NOW + 86_400)
    @updates.stop
    assert_equal 2, @github.calls.size
    @station.settings.save('update_source' => 'prerelease')
    @updates.tick
    @updates.stop
    assert_equal 'v8.2.0-rc.2', @updates.summary[:available]
    @station.settings.save('update_mode' => 'off')
    @updates.tick(NOW + 10 * Updates::DAY)
    assert_equal 3, @github.calls.size
    assert_nil @updates.summary[:available]
    select('custom')
    assert_equal 4, @github.calls.size
    assert_empty Dir.children(@tmp)
  end

  def test_wait_for_active_job_and_do_not_repeat_it_after_restart
    disc = { letter: 'X', id: [7, 345], kind: 'dvd_video', mounted: true, label: 'Film', size: 2048 }
    @device.define_singleton_method(:probe) { |_| ['Drive', disc] }
    @station.settings.save('drives' => ['X'])
    @station.start
    wait_for { @station.snapshot[:drives].first[:state] == 'running' }
    @updates.prepare(select)
    @updates.stop
    assert_equal 'waiting', @updates.summary[:phase]
    refute @updates.tick
    refute File.exist?(@request)
    assert_raises(Problem) { @station.exclusive {} }
    assert_raises(Problem) { @station.command('drain') }
    @station.command('cancel', 'X')
    wait_for { @station.snapshot[:drives].first[:state] == 'cancelled' }
    assert @updates.tick
    request = JSON.parse(File.read(@request))
    assert_equal ['v8.1.0', DIGEST], request.values_at('ref', 'digest')
    assert_equal %w[digest ref resume], request.keys.sort
    @station.stop
    @station = Station.new(@dir, @device, {}, interval: 0.02, autostart: false)
    @station.resume_after_update(request.fetch('resume'))
    @station.start
    wait_for { @station.snapshot[:drives].first[:state] == 'skipped' }
    assert_equal 1, @station.journal.jobs.size
    disc[:id] = [8, 456]
    wait_for { @station.snapshot[:drives].first[:state] == 'running' }
  end

  def test_integrity_failure_expired_offer_and_cancellation_reopen_queue
    old = select
    current = select
    assert_raises(Problem) { @updates.prepare(old) }
    @github.downloaded = 'tampered'
    @updates.prepare(current)
    @updates.stop
    assert_match(/SHA-256/, @updates.details[:error])
    assert_empty Dir.children(@tmp)
    @github.downloaded = 'verified'
    @updates.prepare(current)
    @updates.stop
    @updates.cancel
    assert_equal 'idle', @updates.summary[:phase]
    assert_empty Dir.children(@tmp)
    @github.responses['/releases/latest']['tag_name'] = 'v9.1.2'
    @updates.prepare(current)
    @updates.stop
    assert_match(/changed/, @updates.details[:error])
    assert_empty Dir.children(@tmp)
  end

  def test_recheck_main_after_a_long_rip_and_read_launcher_result_once
    @updates.prepare(select('main'))
    @updates.stop
    @github.responses['/git/ref/heads/main']['object']['sha'] = 'a' * 40
    @github.responses["/commits/#{'a' * 40}/statuses?per_page=100"] = []
    refute @updates.tick(Time.now + 120)
    @updates.stop
    assert_equal 'idle', @updates.summary[:phase]
    assert_match(/no verified ZIP/, @updates.details[:error])
    refute File.exist?(@request)
    @station.settings.save('update_mode' => 'off')
    result = File.join(@tmp, 'update-result.json')
    File.write(result, JSON.generate(ok: false, message: 'Previous application restored.'))
    @updates.tick
    refute File.exist?(result)
    after = Updates.new(@station, @dir, github: @github, launched: true)
    assert_equal 'Previous application restored.', after.details[:history].first['message']
    assert_equal 'error', after.details[:history].first['level']
  end

  def test_ruby_updates_compare_builds_and_wait_for_the_launcher
    runtime = RubyInstallerUpdate.new(@dir)
    response = {installed:'4.0.10-1',version:'4.0.9-2',digest:DIGEST}
    staged = []
    root = @tmp
    runtime.define_singleton_method(:supported?) { true }
    runtime.define_singleton_method(:run) do |*args|
      next JSON.generate(response) if args.empty?
      staged << args
      Dir.mkdir(File.join(root,"ruby-#{args[1]}"))
    end
    @updates = Updates.new(@station, @dir, github: @github, runtime: runtime, launched: true)
    assert_raises(Problem) { @updates.prepare(select('ruby')) }
    response[:version] = response[:installed]
    assert_raises(Problem) { @updates.prepare(select('ruby')) }
    response[:version] = '4.0.10-2'
    token = select('ruby')
    @updates.prepare(token)
    @updates.stop
    assert_equal 'waiting', @updates.summary[:phase]
    assert_equal ['-Build','4.0.10-2','-Digest',DIGEST], staged.last.drop(2)
    @updates.cancel
    assert_empty Dir.children(@tmp)
    @updates.prepare(token)
    @updates.stop
    assert @updates.tick
    request = JSON.parse(File.read(@request))
    assert_equal 'Ruby 4.0.10-2', request['ref']
    assert_equal staged.last[1], request['ruby_id']
    assert_empty @github.calls
  end

  def test_main_install_uses_the_checked_commit_and_detects_it_after_restart
    @updates.prepare(select('main'))
    @updates.stop
    refute @updates.tick
    @updates.stop
    assert @updates.tick
    assert_equal SHA, JSON.parse(File.read(@request)).fetch('ref')
    assert_equal 3, @github.calls.count('/git/ref/heads/main')
    FileUtils.mkdir_p(File.join(@dir, 'app'))
    File.write(File.join(@dir, 'app', 'update-source.json'), JSON.generate(ref: SHA, version: VERSION))
    after = GitHub.new(@dir)
    after.responses = @github.responses
    assert after.lookup('main').first[:current]
    refute after.lookup('main').first[:newer]
  end

  def test_admin_api_rejects_unconfirmed_requests_and_arbitrary_urls
    @web = Web.new(@station, port: 0, home: @dir)
    @web.instance_variable_set(:@updates, @updates)
    @thread = Thread.new { @web.start }
    http = AdminClient.setup(@web)
    headers = { 'Content-Type' => 'application/json', 'X-RipStation' => '1' }
    assert_equal '401', Net::HTTP.get_response(URI("http://127.0.0.1:#{http.port}/api/updates")).code
    assert_equal '200', http.post('/api/updates/check', '{"source":"custom"}', headers).code
    @updates.stop
    item = JSON.parse(http.get('/api/updates').body).dig('checks', 'custom', 'items').last
    request = { token: item.fetch('token'), confirm: true }
    [request.merge(confirm: false), request.merge(url: 'https://example.invalid'),
     request.merge(token: 'fake')].each do |bad|
      assert_equal '422', http.post('/api/updates/install', JSON.generate(bad), headers).code
    end
    assert_equal '200', http.post('/api/updates/install', JSON.generate(request), headers).code
    @updates.stop
    assert_equal 'v0.0.0', @updates.summary[:target]
  end
end
