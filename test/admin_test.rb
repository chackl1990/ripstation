# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../app/web'
require_relative 'admin_client'

class AdminTest < Minitest::Test
  include RipStation
  HEADERS = { 'X-RipStation' => '1', 'Content-Type' => 'application/json' }.freeze
  PROXY = HEADERS.merge('X-Forwarded-For' => '192.168.10.22', 'X-Forwarded-Proto' => 'https').freeze

  def setup
    @dir = Dir.mktmpdir
    @file = File.join(@dir, 'config', 'admin.json')
    FileUtils.mkdir_p(File.dirname(@file))
    @secret = 'A sample password ä!'
    @password = JSON.generate(password: @secret)
  end

  def start_web
    @station = Station.new(@dir, Demo.new, {}, autostart: false)
    @web = Web.new(@station, port: 0, home: @dir)
    @thread = Thread.new { @web.start }
    @http = AdminClient.new('127.0.0.1', @web.port, nil)
  end

  def stop_web
    return unless @thread
    @web.shutdown
    raise 'Admin test server did not stop' unless @thread.join(10)
    @thread = nil
  end

  def teardown
    stop_web
  ensure
    FileUtils.remove_entry(@dir)
  end

  def test_locked_session_retries_only_a_confirmed_1271_and_only_once
    start_web
    @station.define_singleton_method(:demo) { false }
    @station.settings.save('power' => true)
    calls = []
    replies = []
    @web.define_singleton_method(:run_power) do |*args|
      calls << args
      replies.shift || raise('Unexpected power request')
    end
    locked = ["Der Computer ist gesperrt.(1271)\r\n", 247]
    replies.push(locked, ['', 0])
    @web.send(:power, 'shutdown')
    assert_equal [%w[/s], %w[/s /f]], calls
    assert_includes @station.journal.recent.first[:message], '1271'
    calls.clear
    replies.push(['', 1271], locked)
    error = assert_raises(Problem) { @web.send(:power, 'reboot') }
    assert_includes error.message, 'Restart with /f failed'
    assert_equal [%w[/r], %w[/r /f]], calls
    calls.clear
    replies.push(['Unrelated error (247)', 247], ['Other error (1271)', 5])
    2.times { assert_raises(Problem) { @web.send(:power, 'shutdown') } }
    @station.settings.save('power' => true, 'force_if_locked' => false)
    replies << locked
    assert_raises(Problem) { @web.send(:power, 'shutdown') }
    assert_equal [%w[/s], %w[/s], %w[/s]], calls
  end

  def test_failed_power_action_reports_windows_error_and_allows_retry
    start_web
    client = AdminClient.setup(@web)
    calls = []
    @web.define_singleton_method(:run_power) do |flag|
      calls << flag
      case calls.length
      when 1 then ["Zugriff verweigert (5)\r\n", 5]
      when 2 then raise Errno::ENOENT, 'shutdown.exe'
      else ['', 0]
      end
    end
    @station.define_singleton_method(:demo) { false }
    @station.settings.save('power' => true)
    send_action = ->(action) { client.post('/api/action', JSON.generate(action: action), HEADERS) }
    response = send_action.call('shutdown')
    assert_equal '422', response.code
    message = JSON.parse(response.body).fetch('error')
    assert_includes message, 'shutdown.exe exit 5'
    assert_includes message, 'Zugriff verweigert'
    assert_includes message, 'Shut down the system'
    assert_equal message, @station.journal.recent.first[:message]
    assert_includes send_action.call('shutdown').body, 'could not start shutdown.exe'
    assert_equal '200', send_action.call('reboot').code
    assert_equal %w[/s /s /r], calls
  end

  def test_saved_video_report_survives_restart_without_a_disc
    start_web
    @station.journal.finish(drive: 'Z', time: Time.now.iso8601, state: 'completed', label: 'Film',
                            kind: 'bluray_video', video_report: 'Packet timing details')
    stop_web
    start_web
    client = AdminClient.setup(@web)
    row = JSON.parse(client.get('/api/history').body).first
    refute row.key?('video_report')
    id = row.fetch('video_report_id')
    assert_equal id, @station.journal.drive_rips.first.fetch(:video_report_id)
    path = "/api/video-reports/#{id}"
    assert_equal '401', @http.get(path).code
    assert_equal 'Packet timing details', JSON.parse(client.get(path).body).fetch('text')
  end

  def test_hard_lock_closes_idle_and_reused_sockets
    start_web
    admin = @web.instance_variable_get(:@admin)
    http = Net::HTTP.new('127.0.0.1', @web.port, nil)
    http.max_retries = 0
    http.read_timeout = 3
    http.start do |session|
      assert_equal '200', session.get('/').code
      admin.block('127.0.0.1', 'hard')
      assert_raises(EOFError, Errno::ECONNRESET, Errno::EPIPE) { session.get('/', PROXY) }
    end
    # A new direct connection must close even if it sends no HTTP headers.
    TCPSocket.open('127.0.0.1', @web.port) do |socket|
      assert IO.select([socket], nil, nil, 3), 'Hard lock waited for a request'
      assert_raises(EOFError, Errno::ECONNRESET) { socket.readpartial(1) }
    end
    admin.unblock('127.0.0.1')
    assert_equal '200', @http.get('/').code
  end

  def test_a_delayed_login_does_not_block_the_dashboard
    start_web
    browser = AdminClient.setup(@web)
    browser.read_timeout = 3
    waiting = Queue.new
    release = Queue.new
    @web.instance_variable_get(:@admin).define_singleton_method(:sleep) do |delay|
      waiting << delay
      release.pop(timeout: 10)
    end
    login = Thread.new { @http.post('/api/login', JSON.generate(password: 'wrong'), HEADERS) }
    begin
      assert waiting.pop(timeout: 5), 'Login never reached its delay'
      assert_equal '200', browser.get('/api/status').code
      assert login.alive?
    ensure
      release << true
      login.join
    end
    assert_equal '422', login.value.code
  end

  def test_puma_request_limits_and_production_errors
    start_web
    # Reject at header time, without waiting for a body or returning a stack trace.
    { 'Transfer-Encoding: chunked' => 400, "Content-Length: #{BackupFormat::LIMIT + 1}" => 413 }.each do |header, code|
      TCPSocket.open('127.0.0.1', @web.port) do |socket|
        socket.write("POST /api/login HTTP/1.1\r\nHost: localhost\r\n#{header}\r\nConnection: close\r\n\r\n")
        assert IO.select([socket], nil, nil, 3), 'Puma waited for a rejected request body'
        reply = socket.readpartial(4096)
        assert_match(%r{\AHTTP/1\.[01] #{code}\b}, reply)
        refute_match(/\.rb:\d+|HttpParserError/, reply)
      end
    end
    client = AdminClient.setup(@web)
    assert_equal '405', client.delete('/api/status').code
    assert_equal '403', client.post('/api/action', '{}', HEADERS.merge('Sec-Fetch-Site' => 'cross-site')).code
    assert_equal '422', client.post('/api/action', ' ' * 32_769, HEADERS).code
    assert_equal '200', client.get('/api/status').code
  end

  def test_encrypted_requests_are_single_use_and_bound_to_the_endpoint_and_cookie
    start_web
    raw = Net::HTTP.new('127.0.0.1', @web.port, nil)
    assert_equal '401', raw.get('/api/secret-key?purpose=smb%2Fconnect').code
    assert_equal '422', raw.post('/api/setup', @password, HEADERS).code
    wrong = SecretClient.seal(raw, '/api/login', @password, HEADERS)
    assert_equal '422', raw.post('/api/setup', wrong, HEADERS).code
    changed = JSON.parse(SecretClient.seal(raw, '/api/setup', @password, HEADERS))
    changed['sealed'][0] = changed['sealed'][0] == 'A' ? 'B' : 'A'
    assert_equal '422', raw.post('/api/setup', changed.to_json, HEADERS).code
    refute File.exist?(@file)
    assert_equal '200', @http.post('/api/setup', @password, HEADERS).code
    body = SecretClient.seal(raw, '/api/login', @password, PROXY)
    refute_includes body, @secret
    assert_equal '200', raw.post('/api/login', body, PROXY).code
    assert_equal '422', raw.post('/api/login', body, PROXY).code
    other = SecretClient.seal(raw, '/api/login', @password, HEADERS)
    cookies = HEADERS.merge('Cookie' => "#{Admin::COOKIE}=changed")
    assert_equal '422', raw.post('/api/login', other, cookies).code
    old = SecretClient.seal(raw, '/api/login', @password, HEADERS)
    later = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 91
    @web.instance_variable_get(:@secrets).define_singleton_method(:now) { later }
    assert_equal '422', raw.post('/api/login', old, HEADERS).code
  end

  def test_authentication_scope_and_password_reset
    start_web
    login = @http.get('/')
    assert_equal VERSION, login['X-RipStation-Version']
    assert_includes login.body, 'data-mode="setup"'
    assert_includes @http.get('/', PROXY).body, 'data-mode="local"'
    %w[/api/status /api/usage /api/system /api/processes /api/settings /api/logs /api/admin/logins /api/history /app.js /settings.js /login-log.js /system.js].each do |url|
      assert_equal '401', @http.get(url).code
    end
    %w[action admin/whitelist-login backup/export setup/ processes settings].each do |url|
      assert_equal '401', @http.post('/api/' + url, '{}', HEADERS).code
    end
    assert_equal '422', @http.post('/api/setup', @password, PROXY).code
    assert_equal '422', @http.post('/api/setup', '{"password":"short"}', HEADERS).code
    refute File.exist?(@file)
    first = @http.post('/api/setup', @password, HEADERS)
    assert_equal '200', first.code
    assert_match(/HttpOnly; SameSite=Strict/, first['Set-Cookie'])
    assert_equal '422', @http.post('/api/setup', @password, HEADERS).code
    assert_equal '422', @http.post('/api/login', '{"password":"incorrect"}', PROXY).code
    record = JSON.parse(File.read(@file))
    refute_includes record.to_json, @secret
    assert_match(/\A[0-9a-f]{32}\z/, record['salt'])
    assert_match(/\A[0-9a-f]{64}\z/, record['hash'])
    backup = @station.export_backup(history: true, logs: true)
    [@secret, record['salt'], record['hash']].each { |value| refute_includes backup, value }
    local = HEADERS.merge('Cookie' => first['Set-Cookie'].split(';').first)
    remote = @http.post('/api/login', @password, PROXY)
    assert_includes remote['Set-Cookie'], 'Secure'
    lan = PROXY.merge('Cookie' => remote['Set-Cookie'].split(';').first)
    assert_equal '200', @http.get('/api/settings', lan).code
    assert_equal '200', @http.post('/api/logout', '{}', local).code
    assert_equal '401', @http.get('/api/status', local).code
    assert_equal '200', @http.get('/api/status', lan).code
    File.delete(@file)
    assert_equal '401', @http.get('/api/status', lan).code
    assert_equal '422', @http.post('/api/setup', @password, PROXY).code
    assert_equal '200', @http.post('/api/setup', @password, HEADERS).code
    replacement = JSON.parse(File.read(@file))
    refute_equal record['salt'], replacement['salt']
    refute_equal record['hash'], replacement['hash']
    assert_equal '401', @http.get('/api/status', lan).code
    File.write(@file, 'invalid')
    assert_equal '422', @http.post('/api/login', @password, HEADERS).code
    assert_equal '422', @http.post('/api/setup', @password, HEADERS).code
  end

  def test_session_timeout_and_sign_in_throttling
    admin = Admin.new(@dir)
    now = 0
    admin.define_singleton_method(:clock) { now }
    args = { setup: false, peer: '192.168.0.1', local: false }
    token = admin.login(@secret, setup: true, local: true, peer: '127.0.0.1')
    assert admin.authenticated?(token)
    waits = []
    admin.define_singleton_method(:sleep) { |time| waits << time }
    5.times { assert_equal 'Incorrect admin password', assert_raises(Problem) { admin.login('wrong', **args) }.message }
    assert_equal 'Incorrect admin password', assert_raises(Problem) { admin.login(@secret, **args) }.message
    assert_equal [5] * 6, waits
    assert_equal [{ rule: args[:peer], lock: 'soft' }], admin.blocked
    restarted = Admin.new(@dir)
    assert_equal admin.blocked, restarted.blocked
    restarted.define_singleton_method(:sleep) { |_| }
    assert_raises(Admin::Rejected) { restarted.login(@secret, **args) }
    assert restarted.login(@secret, **args.merge(peer: '192.168.0.2'))
    now += 86_400
    assert_raises(Admin::Rejected) { admin.login(@secret, **args) }
    admin.unblock(args[:peer])
    assert admin.authenticated?(admin.login(@secret, **args))
    now = Admin::LIFETIME
    refute admin.authenticated?(token)
  end

  def test_proxy_address_rules_and_manual_locks
    start_web
    client = AdminClient.setup(@web)
    rule = '10.0.0.1-10.0.0.12'
    config = @station.settings.current.merge('trusted_proxies' => '127.0.0.1, 192.168.10.1/24',
                                             'login_whitelist' => '10.0.0.3, 10.1.1.5-10.1.1.7')
    url = '/api/admin/blocked'
    assert_equal '127.0.0.1', JSON.parse(client.get(url, PROXY).body)['client']
    assert_equal '422', client.post('/api/settings', config.to_json, PROXY).code
    assert_equal '200', client.post('/api/settings', config.to_json, HEADERS).code
    log_url = '/api/admin/logins'
    headers = PROXY.merge('X-Forwarded-For' => '10.0.0.3, 10.0.0.6, 192.168.10.9')
    assert_equal '10.0.0.6', JSON.parse(client.get(url, headers).body)['client']
    assert_equal '2001:db8::5', JSON.parse(client.get(url, 'X-Real-IP' => '2001:db8::5').body)['client']
    post = ->(name, values) { client.post("/api/admin/#{name}", JSON.generate(values), HEADERS) }
    assert_equal '422', post.call('block', rule: '10.0.0.3', lock: 'hard', confirm: true).code
    assert_equal '200', post.call('block', rule: rule, lock: 'soft', confirm: true).code
    @station.journal.record_login('10.0.0.6', success: false, setup: false)
    @station.journal.record_login('10.1.1.6', success: true, setup: false)
    log = JSON.parse(client.get(log_url).body)
    assert_equal 'soft', log['rules']['10.0.0.6']
    assert_equal 'whitelist', log['rules']['10.1.1.6']
    assert_equal '200', client.get(url, headers).code
    assert_equal '200', post.call('block', rule: rule, lock: 'hard', confirm: true).code
    assert_equal [{ rule: rule, lock: 'hard' }], Admin.new(@dir).blocked
    assert_raises(EOFError, Errno::ECONNRESET) { client.get(url, headers) }
    after_lock = JSON.parse(client.get(log_url).body)
    assert_equal 'hard', after_lock['rules']['10.0.0.6']
    assert_equal log['entries'], after_lock['entries']
    assert_equal '200', client.get(url, 'X-Real-IP' => '10.0.0.3').code
    assert_equal '200', client.get(url, 'X-Real-IP' => '10.0.0.13').code
    assert_equal '200', post.call('unblock', rule: rule).code
    assert_equal '200', client.get(url, headers).code
    assert_equal '200', client.post('/api/settings', config.merge('trusted_proxies' => '').to_json, HEADERS).code
    assert_equal '200', post.call('block', rule: '127.0.0.1', lock: 'hard', confirm: true).code
    assert_raises(EOFError, Errno::ECONNRESET, Errno::EPIPE) { client.get('/', PROXY) }
  end

  def test_delayed_identical_response_and_whitelist
    start_web
    @http.post('/api/setup', @password, HEADERS)
    admin = @web.instance_variable_get(:@admin)
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    wrong = @http.post('/api/login', JSON.generate(password: 'different'), HEADERS)
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :>=, 5
    admin.block('127.0.0.1/24', 'soft')
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    denied = @http.post('/api/login', @password, HEADERS)
    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :>=, 5
    assert_equal [wrong.code, wrong.body], [denied.code, denied.body]
    assert_equal '422', denied.code
    refute denied['Set-Cookie']
    assert_equal [false, false, true], @station.journal.logins.map { |r| r[:success] }
    admin.whitelist = ['127.0.0.1']
    assert_equal '200', @http.post('/api/login', @password, HEADERS).code
    admin.define_singleton_method(:sleep) { |_| }
    6.times do
      assert_raises(Admin::Rejected) { admin.login('wrong', peer: '127.0.0.1', setup: false, local: true) }
    end
    assert_equal 1, admin.blocked.length
  end

  def test_login_log_uses_trusted_client_and_persists_without_secrets
    start_web
    setup = @http.post('/api/setup', @password, HEADERS)
    auth = HEADERS.merge('Cookie' => setup['Set-Cookie'].split(';').first)
    url = '/api/admin/logins'
    assert_equal '200', @http.post('/api/login', @password, PROXY).code
    cfg = @station.settings.current.merge('trusted_proxies' => '127.0.0.1, 10.1.1.0/24', 'name' => 'Station Two')
    assert_equal '200', @http.post('/api/settings', cfg.to_json, auth).code
    forwarded = PROXY.merge('X-Forwarded-For' => '192.0.2.7, 203.0.113.29, 10.1.1.3')
    @web.instance_variable_get(:@admin).define_singleton_method(:sleep) { |_| }
    bad = @http.post('/api/login', JSON.generate(password: 'private-test-input'), forwarded)
    assert_equal '422', bad.code
    remote = @http.post('/api/login', @password, HEADERS.merge('X-Real-IP' => '2001:db8::3'))
    assert_equal '200', remote.code
    entries = JSON.parse(@http.get(url, auth).body).fetch('entries')
    assert_equal %w[2001:db8::3 203.0.113.29 127.0.0.1 127.0.0.1], entries.map { |row| row['ip'] }
    assert_equal [true, false, true, true], entries.map { |row| row['success'] }
    assert_equal [false, false, false, true], entries.map { |row| row['setup'] }
    entries.each do |row|
      assert_equal %w[ip setup success time], row.keys.sort
      assert_in_delta Time.now.to_f, Time.iso8601(row['time']).to_f, 30
    end
    on_disk = File.read(@station.journal.login_files.last)
    [@secret, 'private-test-input', remote['Set-Cookie'].split(';').first.split('=').last].each do |secret|
      refute_includes on_disk, secret
    end
    refute_includes @station.export_backup(history: true, logs: true), '203.0.113.29'
    refute_includes @http.get('/api/logs', auth).body, '203.0.113.29'
    stop_web
    start_web
    assert_equal entries, JSON.parse(JSON.generate(@station.journal.logins))
  end

  def test_login_log_whitelist_adds_only_a_recorded_ip_to_current_settings
    start_web
    client = @http
    client.cookie = client.post('/api/setup', @password, HEADERS)['Set-Cookie'].split(';').first
    config = @station.settings.current.merge('name' => 'Kept', 'trusted_proxies' => '127.0.0.1',
                                             'login_whitelist' => '198.51.100.0/24')
    assert_equal '200', client.post('/api/settings', config.to_json, HEADERS).code
    admin = @web.instance_variable_get(:@admin)
    ip = '192.168.10.22'
    admin.block(ip, 'soft')
    admin.define_singleton_method(:sleep) { |_| }
    assert_equal '422', @http.post('/api/login', @password, PROXY).code
    url = '/api/admin/whitelist-login'
    body = JSON.generate(ip: ip, confirm: true)
    assert_equal '422', client.post(url, JSON.generate(ip: ip, confirm: false), HEADERS).code
    %w[192.168.10.50 192.168.10.22/24 office.example 192.168.10.20-192.168.10.23].each do |value|
      assert_equal '422', client.post(url, JSON.generate(ip: value, confirm: true), HEADERS).code
    end
    assert_equal '200', client.post(url, body, PROXY).code
    assert_equal '200', client.post(url, body, HEADERS).code
    assert_equal '200', client.post('/api/settings', config.except('login_whitelist').to_json, PROXY).code
    assert_equal config.merge('login_whitelist' => "198.51.100.0/24, #{ip}"), Settings.new(@dir).current
    assert_equal '200', @http.post('/api/login', @password, PROXY).code
    assert_raises(Problem) { admin.block(ip, 'hard') }
    @station.delete_records('logs', 'all')
    assert_empty @station.journal.logins
    assert_equal '422', client.post(url, body, HEADERS).code
    assert_equal [{ rule: ip, lock: 'soft' }], admin.blocked
  end

  def test_remote_admin_can_edit_the_entire_whitelist_but_not_proxy_trust
    start_web
    client = AdminClient.setup(@web)
    config = @station.settings.current.merge('trusted_proxies' => '127.0.0.1')
    assert_equal '200', client.post('/api/settings', config.to_json, HEADERS).code
    ['10.0.0.1, 2001:db8::1', '10.0.1.0/24, 10.1.1.1-10.1.1.9, office.example', ''].each do |rules|
      change = config.merge('login_whitelist' => rules)
      assert_equal '200', client.post('/api/settings', change.to_json, PROXY).code
      assert_equal change, Settings.new(@dir).current
      assert_equal rules, JSON.parse(client.get('/api/settings', PROXY).body)['config']['login_whitelist']
    end
    assert_equal '422', client.post('/api/settings', config.merge('trusted_proxies' => '').to_json, PROXY).code
    assert_equal config, @station.settings.current
  end

  def test_address_rules_and_dns_ttl
    now = 0
    responses = 0
    record = Struct.new(:ttl, :address)
    dns = AddressRules::DNS.new
    dns.define_singleton_method(:now) { now }
    dns.define_singleton_method(:lookup) do |name|
      raise name unless name == 'station.example'
      responses += 1
      [record.new(responses == 1 ? 10 : 120, "192.0.2.#{responses}"), record.new(150, '2001:db8::12')]
    end
    rules = AddressRules.new(%w[10.0.0.1/24 10.1.0.1-10.1.0.12 station.example], dns: dns)
    %w[10.0.0.0 10.0.0.255 10.1.0.1 10.1.0.12 192.0.2.1 2001:db8::12].each { |ip| assert rules.include?(ip), ip }
    %w[10.0.1.0 10.1.0.0 10.1.0.13].each { |ip| refute rules.include?(ip), ip }
    now = 59
    assert rules.include?('192.0.2.1')
    now = 60
    refute rules.include?('192.0.2.1')
    assert rules.include?('192.0.2.2')
    now = 179
    assert rules.include?('192.0.2.2')
    now = 180
    assert rules.include?('192.0.2.3')
    assert_equal 3, responses
    %w[10.0.0.1/33 10.0.0.12-10.0.0.1 999.1.2.3 *.example 10.0.0.1-::1].each do |bad|
      assert_raises(Problem) { AddressRules.normalize(bad) }
    end
  end

  def test_stay_signed_in_cookie_and_restart
    start_web
    regular = @http.post('/api/setup', @password, HEADERS)
    refute_includes regular['Set-Cookie'], 'Max-Age'
    assert_equal '422', @http.post('/api/login', JSON.generate(password: @secret, remember: 'false'), PROXY).code
    assert_equal '422', @http.post('/api/login', JSON.generate(password: @secret, remember: true, days: 100), PROXY).code
    file = File.join(@dir, 'config', 'sessions.json')
    refute File.exist?(file)
    remembered = @http.post('/api/login', JSON.generate(password: @secret, remember: true), PROXY)
    assert_equal '200', remembered.code
    cookie = remembered['Set-Cookie']
    %W[HttpOnly Secure SameSite=Strict Max-Age=#{Admin::REMEMBER_LIFETIME}].each { |flag| assert_includes cookie, flag }
    token = cookie.split(';').first.split('=').last
    stored = File.read(file)
    refute_includes stored, token
    refute_includes stored, @secret
    backup = @station.export_backup(history: true, logs: true)
    refute_includes backup, token
    refute_includes backup, JSON.parse(stored).keys.first
    stop_web
    start_web
    headers = PROXY.merge('Cookie' => cookie.split(';').first)
    assert_equal '401', @http.get('/api/status', 'Cookie' => regular['Set-Cookie'].split(';').first).code
    assert_equal '200', @http.get('/api/status', headers).code
    refute @http.get('/api/usage', headers)['Set-Cookie']
    now = Time.now.to_i + Admin::RENEW_INTERVAL
    @web.instance_variable_get(:@admin).define_singleton_method(:timestamp) { now }
    renewed = @http.get('/api/status', headers)
    assert_includes renewed['Set-Cookie'], "Max-Age=#{Admin::REMEMBER_LIFETIME}"
    assert_includes renewed['Set-Cookie'], 'Secure'
    logout = @http.post('/api/logout', '{}', headers)
    assert_includes logout['Set-Cookie'], 'Max-Age=0'
    assert_equal '401', @http.get('/api/status', headers).code
    refute Admin.new(@dir).authenticated?(token)
  end

  def test_remembered_sessions_expire_independently_and_cannot_survive_password_reset
    admin = Admin.new(@dir)
    now = Time.now.to_i
    admin.define_singleton_method(:timestamp) { now }
    args = { local: true, remember: true, peer: '127.0.0.1' }
    active = admin.login(@secret, setup: true, **args)
    idle = admin.login(@secret, setup: false, **args)
    now += Admin::REMEMBER_LIFETIME - 1
    assert admin.authenticated?(active)
    now += 1
    admin = Admin.new(@dir)
    admin.define_singleton_method(:timestamp) { now }
    refute admin.authenticated?(idle)
    assert admin.authenticated?(active)
    file = File.join(@dir, 'config', 'sessions.json')
    previous = File.read(file)
    File.delete(@file)
    refute admin.authenticated?(active)
    admin.login(@secret, setup: true, **args)
    File.write(file, previous)
    refute Admin.new(@dir).authenticated?(active)
    File.write(file, 'damaged')
    refute Admin.new(@dir).authenticated?(active)
  end
end
