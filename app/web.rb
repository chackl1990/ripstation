# frozen_string_literal: true

require 'uri'
require 'open3'
require_relative 'station_server'
require 'ipaddr'
require 'socket'
require_relative 'updates'
require_relative 'station'
require_relative 'system_usage'
require_relative 'system_info'
require_relative 'admin'
require_relative 'secret_transport'
require_relative 'file_browser'

module RipStation
  ROOT = File.expand_path('..', __dir__)
  # Bundled tools are independent of admin-configured third-party programs.
  TOOLS = { dd: 'dd/dd.exe', cue: 'cue/CUETools.Ripper.Console.exe', ffmpeg: 'ffmpeg/bin/ffmpeg.exe',
            ffprobe: 'ffmpeg/bin/ffprobe.exe', mkvmerge: 'mkvmerge/mkvmerge.exe', mvc: 'mvc/libavsmvc.dll' }
          .transform_values { |p| File.join(ROOT, 'tools', p) }
  makemkv = %w[ProgramFiles(x86) ProgramFiles].filter_map { |key| ENV[key] }.flat_map do |base|
    %w[makemkvcon64.exe makemkvcon.exe].map { |exe| File.join(base, 'MakeMKV', exe) }
  end
  TOOLS[:makemkv] = makemkv.find { |exe| File.file?(exe) } || File.join(ROOT, 'tools', 'makemkv', 'makemkvcon64.exe')
  TOOLS[:avisynth] = File.join(ENV.fetch('SystemRoot', 'C:/Windows'), 'System32', 'avisynth.dll')
  TOOLS.freeze

  class Web
    class NotFound < StandardError; end

    attr_reader :exit_code

    def port = @server.port

    def shutdown
      @stopping = true
      @server.stop
    end

    def initialize(station, port:, home:, console: RuntimeLog::Console.new)
      @station, @home = station, home
      @admin = Admin.new(home)
      @secrets = SecretTransport.new
      @files = FileBrowser.new(home, station)
      @updates = Updates.new(station, home)
      @console = console
      @usage = station.demo ? Demo::USAGE : {}
      @exit_code = 0
      @boot = station.settings.current
      @proxy_dns = AddressRules::DNS.new
      login_settings(@boot)
      @lan = @boot['lan'] && !station.demo
      @hosts = ['localhost', '127.0.0.1', Socket.gethostname.downcase]
      @hosts.concat(Socket.ip_address_list.select(&:ipv4?).map(&:ip_address))
      @hosts.concat(@boot['hosts'].downcase.split(',').map(&:strip)) if @lan
      @server = StationServer.new(self, @lan ? '0.0.0.0' : '127.0.0.1', port) do |ip|
        @admin.hard_locked?(ip) && !@proxies.include?(ip)
      end
    end

    def start
      # One reader per station, regardless of the number of web clients.
      if Gem.win_platform? && !@station.demo
        sampler = Thread.new do
          begin
            require_relative 'windows_gpu'
            gpu = WindowsGpu.new
          rescue LoadError, StandardError => e
            @station.journal.log("GPU monitoring unavailable · #{e.message}", nil, 'warning')
          end
          usage = SystemUsage.new(Windows, gpu: gpu)
          begin
            loop do
              @usage = usage.sample
              sleep 2
            end
          ensure
            usage.close
          end
        end
      end
      watcher = Thread.new do
        loop do
          sleep 1
          signal = File.join(@home, 'tmp', 'stop')
          if File.file?(signal)
            File.delete(signal)
            begin
              @station.exclusive { shutdown }
              break
            rescue Problem => e
              File.write(signal + '.refused', 'busy')
              @station.journal.log(e.message, nil, 'warning')
            end
          end
          if @updates.tick
            @exit_code = 21
            shutdown
            break
          end
          next unless @station.shutdown_due?
          begin
            power('shutdown')
          rescue StandardError => e
            @station.journal.log(e.message, nil, 'error')
          end
        end
      end
      listener = @server.run
      @server.stop if @stopping
      listener.value
    ensure
      sampler&.kill&.join
      watcher&.kill
      @updates.stop
      @station.stop
    end

    # Rack interface. Keep the actual socket address separate from the
    # forwarded client throughout local-only and trusted proxy checks.
    def call(env)
      client = client_ip(env.fetch('REMOTE_ADDR'), env['HTTP_X_FORWARDED_FOR'] || env['HTTP_X_REAL_IP'])
      if @admin.hard_locked?(client)
        env.fetch('rack.hijack').call.close
        return [-1, {}, []]
      end

      headers = {
        'content-security-policy' => "default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; object-src 'none'; frame-ancestors 'none'; base-uri 'none'; form-action 'self'",
        'x-content-type-options' => 'nosniff', 'cache-control' => 'no-store',
        'content-type' => 'application/json; charset=utf-8'
      }
      status, body = respond(env, headers, client)
      [status, headers, body.is_a?(String) ? [body] : body]
    end

    private

    def session_cookie(env, headers, token, remember: false)
      cookie = "#{Admin::COOKIE}=#{token}; Path=/; HttpOnly; SameSite=Strict"
      cookie += "; Max-Age=#{Admin::REMEMBER_LIFETIME}" if remember
      cookie += '; Max-Age=0' unless token
      cookie += '; Secure' if env['HTTP_X_FORWARDED_PROTO'] == 'https' || env['rack.url_scheme'] == 'https'
      headers['set-cookie'] = cookie
    end

    def login_settings(config)
      @proxies = AddressRules.new(config['trusted_proxies'].split(', '), dns: @proxy_dns)
      @admin.whitelist = config['login_whitelist'].split(', ')
    end

    # Start at the socket peer and stop at the first untrusted hop. Clients
    # outside the configured proxies cannot assert their own login address.
    def client_ip(peer, forwarded)
      current = peer.to_s
      return current unless forwarded && @proxies.include?(current)
      forwarded.split(',', -1).reverse_each do |value|
        break unless @proxies.include?(current)
        value = value.strip
        break if value.empty? || value.match?(%r{[/%\s]})
        address = IPAddr.new(value)
        current = address.native.to_s
      rescue IPAddr::InvalidAddressError
        break
      end
      current
    end

    def sign_in(password, setup:, local:, peer:, remember:)
      session = @admin.login(password, setup: setup, local: local, peer: peer, remember: remember)
    ensure
      @station.journal.record_login(peer, success: !session.nil?, setup: setup)
    end

    def respond(env, headers, client)
      peer = IPAddr.new(env.fetch('REMOTE_ADDR'))
      host = env['HTTP_HOST'].to_s.downcase.sub(/:\d+\z/, '')
      local = peer.loopback? && %w[localhost 127.0.0.1].include?(host) &&
              !%w[FORWARDED X_FORWARDED_FOR X_FORWARDED_HOST X_FORWARDED_PROTO X_REAL_IP].any? { |h| env.key?("HTTP_#{h}") }
      unless @hosts.include?(host) && (peer.loopback? || (@lan && peer.private?))
        return [403, JSON.generate(error: 'Forbidden')]
      end
      path = URI::DEFAULT_PARSER.unescape(env.fetch('PATH_INFO'))
      verb = env.fetch('REQUEST_METHOD')
      query = URI.decode_www_form(env['QUERY_STRING'].to_s).to_h
      token = env['HTTP_COOKIE'].to_s.split(/;\s*/).find { |v| v.start_with?("#{Admin::COOKIE}=") }&.split('=', 2)&.last
      login = verb == 'POST' && %w[/api/setup /api/login].include?(path)
      headers['x-ripstation-version'] = VERSION if local && path == '/'
      issue_key = verb == 'GET' && path == '/api/secret-key'
      public_key = issue_key && %w[setup login].include?(query['purpose'])
      allowed = login || public_key || @admin.authenticated?(token) { session_cookie(env, headers, token, remember: true) }
      unless allowed
        if verb == 'GET'
          if %w[/ /index.html].include?(path)
            page = asset('/login.html', headers)
            mode = @admin.setup? ? (local ? 'setup' : 'local') : 'login'
            return [200, page.sub('ADMIN_MODE', mode).sub('REMEMBER_DAYS', Admin::REMEMBER_DAYS.to_s)]
          end
          if %w[/login.js /secure.js /vendor/noble.js /mark.svg /style.css /vendor/tabler.min.css].include?(path)
            return [200, asset(path, headers)]
          end
        end
        return [401, JSON.generate(error: 'Sign in to RipStation')]
      end
      case verb
      when 'GET'
        return [200, asset(path, headers)] unless path.start_with?('/api/')
        return artwork(path, headers) if path.start_with?('/api/artwork/')
        return job_log(path, headers, query) if path.start_with?('/api/job-logs/')
        result = issue_key ? @secrets.issue(query['purpose'], [client, token]) : get(path, query, local, client)
      when 'POST'
        # JSON and a custom header force a preflight for cross-origin browsers.
        unless env['HTTP_X_RIPSTATION'] == '1' && env['CONTENT_TYPE'].to_s.split(';').first == 'application/json' &&
               !%w[cross-site same-site].include?(env['HTTP_SEC_FETCH_SITE'])
          return [403, JSON.generate(error: 'Forbidden')]
        end
        limit = case path
                when '/api/backup/preview' then BackupFormat::LIMIT
                when '/api/settings' then Settings::MAX_BYTES
                when '/api/jobs', '/api/files/check', '/api/files/sources' then 4 * 1024 * 1024
                else 32_768
                end
        length = env['CONTENT_LENGTH'].to_i
        raise Problem, 'Body too large' unless length.between?(1, limit)
        body = env.fetch('rack.input').read(length)
        raise Problem, 'Invalid body length' unless body && body.bytesize == length
        data = JSON.parse(body.b.delete_prefix("\xef\xbb\xbf".b), allow_duplicate_key: false, max_nesting: 16)
        raise Problem, 'Expected a JSON object' unless data.is_a?(Hash)
        purpose = path.delete_prefix('/api/')
        if SecretTransport::PURPOSES.include?(purpose)
          data = @secrets.open(purpose, [client, token], data)
        end
        if login || path == '/api/logout'
          if login
            unless data.key?('password') && (data.keys - %w[password remember]).empty?
              raise Problem, 'Enter the admin password'
            end
            remember = data.fetch('remember', false)
            session = sign_in(data['password'], setup: path == '/api/setup', local: local, peer: client,
                              remember: remember)
            session_cookie(env, headers, session, remember: remember)
          else
            @admin.logout(token)
            session_cookie(env, headers, nil)
          end
          return [200, JSON.generate(ok: true)]
        end
        if path == '/api/backup/export'
          unless data.keys.sort == %w[history logs] && data.values.all? { |value| [true, false].include?(value) }
            raise Problem, 'Choose whether to include history and logs'
          end
          backup = @station.export_backup(history: data['history'], logs: data['logs'])
          headers['content-disposition'] = "attachment; filename=\"RipStation-Settings-#{Time.now.strftime('%F')}.json\""
          return [200, backup]
        end
        result = post(path, data, local)
      else
        headers['allow'] = 'GET, POST'
        return [405, JSON.generate(error: 'Method not allowed')]
      end
      [200, JSON.generate(result)]
    rescue NotFound
      [404, JSON.generate(error: 'Not found')]
    rescue SmbLoginRequired => e
      [422, JSON.generate(error: e.message, smb: e.target)]
    rescue JSON::ParserError
      [422, JSON.generate(error: 'Invalid JSON. Check the file format and duplicate fields.')]
    rescue Problem, SystemCallError, KeyError, Timeout::Error, SocketError => e
      [422, JSON.generate(error: e.message)]
    rescue StandardError => e
      message = SecretTransport::PURPOSES.include?(purpose) ? 'Encrypted request failed' : e.message
      @station.journal.log("#{e.class}: #{message}", nil, 'error')
      [500, JSON.generate(error: 'Operation failed. See the station log.')]
    end

    def job_log(path, headers, query)
      key = path[%r{\A/api/job-logs/(#{JobLog::SOURCE}(?:-[a-f0-9]{24})?)\.txt\z}, 1]
      raise NotFound unless key
      paths = JobLog.paths(@station.journal.folder, key)
      headers['content-type'] = 'text/plain; charset=utf-8'
      return [404, 'No saved text log is available.'] if paths.empty?
      return [200, JobLog.tail(paths)] if query['tail'] == '1'

      headers['content-disposition'] = "attachment; filename=\"RipStation-#{key}.txt\""
      [200, JobLog.stream(paths)]
    end

    def asset(path, headers)
      path = '/index.html' if path == '/'
      raise NotFound unless path.match?(%r{\A/(vendor/)?[\w.-]+\.(html|css|js|svg|txt)\z})
      file = File.join(ROOT, 'wwwroot', path)
      raise NotFound unless File.file?(file)
      mime = { '.js' => 'application/javascript', '.css' => 'text/css', '.svg' => 'image/svg+xml',
               '.txt' => 'text/plain', '.html' => 'text/html' }
      headers['content-type'] = mime.fetch(File.extname(file)) + '; charset=utf-8'
      headers['cache-control'] = 'public, max-age=3600' if path.start_with?('/vendor/')
      File.binread(file)
    end

    def artwork(path, headers)
      # Only accept identifiers from a live picker. Never proxy user URLs or
      # pass through remote response headers, SVG or other active content.
      match = %r{\A/api/artwork/(movie|album)/([a-f0-9]{24})/([a-zA-Z0-9_@=-]{1,384})\z}.match(path)
      raise Problem unless match
      kind, id, key = match.captures
      bytes = if kind == 'movie'
                @station.movie_poster(id, key)
              else
                @station.album_lookup(id).thumbnail(id, key)
              end
      mime = if bytes&.start_with?("\xff\xd8\xff".b)
               'image/jpeg'
             elsif bytes&.start_with?("\x89PNG\r\n\x1a\n".b)
               'image/png'
             end
      raise Problem unless mime
      headers['content-type'] = mime
      headers['cache-control'] = 'private, max-age=300'
      [200, bytes]
    rescue Problem, SystemCallError, IOError, Timeout::Error, SocketError, OpenSSL::SSL::SSLError,
           Net::HTTPExceptions, URI::InvalidURIError
      # An absent preview is normal and should not clutter the drive logs.
      [404, '']
    end

    def get(path, query, local, client)
      case path
      when '/api/usage' then @usage
      when '/api/admin/blocked' then { ips: @admin.blocked, client: client }
      when '/api/admin/logins'
        entries = @station.journal.logins
        rules = entries.map { |row| row[:ip] }.uniq.to_h { |ip| [ip, @admin.access_rule(ip)] }
        { entries: entries, client: client, rules: rules }
      when '/api/smb/discover' then @files.network(discover: true)
      when '/api/system'
        @system ||= SystemInfo.read(@updates.details[:installed], @console.started)
        @system.merge(console: @console.snapshot(query['since']), encoders: @station.tool_repair&.encoder_results)
      when '/api/jobs' then @station.jobs.merge(encoder_checks: encoder_checks)
      when '/api/jobs/drives' then @station.quality_drives
      when '/api/status'
        processes = @station.programs.status(@station.settings.current['monitored_processes'])
        @station.snapshot.merge(product: PRODUCT_NAME, version: VERSION, stage: RELEASE_STAGE,
                                local: local, update: @updates.summary, processes: processes, encoder_checks: encoder_checks,
                                tool_status: @station.tool_repair&.status, tool_versions: @station.tool_repair&.versions)
      when '/api/processes'
        @station.programs.paths || raise(Problem, 'Cannot read the Windows process list. Try Refresh.')
      when '/api/settings'
        { config: @station.settings.current, available: @station.available, mounted: @station.mounted_drives,
          drive_models: @station.drive_models, encoder_checks: encoder_checks,
          crf_presets: BD3D::ENCODERS['cpu'][:levels], encoders: BD3D::ENCODERS,
          audio_formats: AudioEncoding::FORMATS, local: local, tmdb: @station.tmdb_configured?,
          tools: TOOLS.transform_values { |p| File.file?(p) }, demo: @station.demo }
      when '/api/history' then @station.journal.jobs.map { |job| job.except(:audio_report, :video_report) }
      when %r{\A/api/video-reports/([a-f0-9]{24})\z} then @station.video_report(Regexp.last_match(1))
      when %r{\A/api/audio-reports/([a-f0-9]{24})\z} then @station.audio_report(Regexp.last_match(1))
      when %r{\A/api/album-choices/([a-f0-9]{24})\z}
        id = Regexp.last_match(1)
        @station.album_lookup(id).options(id)
      when '/api/logs' then @station.journal.recent
      when '/api/job-logs' then JobLog.names(@station.journal.folder).map { |name| name.split('-', 3)[1] }.uniq.sort
      when '/api/updates' then @updates.details
      else raise NotFound
      end
    end

    def encoder_checks
      return if @station.demo
      results = @station.tool_repair&.encoder_results || {}
      results.transform_values { |checks| checks.transform_values { |result| result == true } }
    end

    def post(path, data, local)
      case path
      when '/api/files/browse' then return @files.browse(data)
      when '/api/files/sources' then return @files.job_sources(data['paths'], data['recursive'])
      when '/api/files/check' then return @files.check_files(data['paths'])
      when '/api/files/mkdir' then return @files.mkdir(data['path'], data['name'])
      when '/api/smb/connect' then return @files.connect(data)
      when '/api/smb/bookmark'
        raise Problem, 'Choose a saved server' unless data.keys.sort == %w[host name]
        return @files.bookmark(data['host'], data['name'])
      when '/api/admin/whitelist-login'
        raise Problem, 'Confirm the address' unless data.keys.sort == %w[confirm ip] && data['confirm'] == true
        @station.whitelist_login(data['ip'])
        login_settings(@station.settings.current)
      when '/api/admin/block'
        raise Problem, 'Confirm the lock' unless data.keys.sort == %w[confirm lock rule] && data['confirm'] == true
        @admin.block(data['rule'], data['lock'])
      when '/api/admin/unblock'
        raise Problem, 'Select one rule' unless data.keys == ['rule']
        @admin.unblock(data['rule'])
      when '/api/jobs'
        return @station.change_jobs(data)
      when '/api/iso/scan'
        raise Problem, 'Invalid folder request' unless data.keys.sort == %w[path recursive]
        return { paths: @station.scan_isos(data['path'], data['recursive']) }
      when '/api/iso/browse'
        raise Problem, 'Invalid folder request' unless data.keys.sort == %w[offset path]
        return @station.browse_isos(data['path'], data['offset'])
      when '/api/iso/mount'
        raise Problem, 'Choose one ISO file' unless data.keys == ['path']
        return @station.mount_iso(data['path'])
      when '/api/iso/inspect'
        raise Problem, 'Choose an ISO drive' unless data.keys == ['drive']
        return @station.iso_image(data['drive'])
      when '/api/iso/eject'
        unless data.keys.sort == %w[confirm drive path] && data['confirm'] == true
          raise Problem, 'Confirm ISO ejection first'
        end
        @station.eject_iso(data['drive'], data['path'])
      when '/api/updates/check'
        raise Problem, 'Choose an update source' unless data.keys == ['source']
        @updates.check(data['source'])
      when '/api/updates/install'
        raise Problem, 'Confirm the selected update first' unless data.keys.sort == %w[confirm token] && data['confirm'] == true
        @updates.prepare(data['token'])
      when '/api/updates/cancel'
        raise Problem, 'Invalid cancellation request' unless data.empty?
        @updates.cancel
      when '/api/process'
        raise Problem, 'Invalid process switch' unless data.keys.sort == %w[on path]
        @station.switch_process(data['path'], data['on'])
      when '/api/settings'
        @station.configure(data, local: local)
        login_settings(@station.settings.current)
        return { restart: restart_needed?(data) }
      when '/api/tools/repair'
        raise Problem, 'Select one tool' unless data.keys == ['tool']
        @station.retry_tool(data['tool'], local: local)
      when '/api/backup/preview'
        preview = @station.preview_backup(data, local: local)
        return preview.merge(restart: restart_needed?(preview[:after][:settings]))
      when '/api/backup/import'
        raise Problem, 'Confirm the import first' unless data['confirm'] == true && data.keys.sort == %w[confirm token]
        restored = @station.restore_backup(data.fetch('token'), local: local)
        login_settings(restored)
        return { ok: true, restart: restart_needed?(restored), port: restored['port'] }
      when '/api/records/delete'
        raise Problem, 'Confirm deletion first' unless data['confirm'] == true && data.keys.sort == %w[confirm scope section]
        @station.delete_records(data.fetch('section'), data.fetch('scope'))
        @console.purge(data['scope']) if data['section'] == 'logs'
      when '/api/rename', '/api/title'
        raise Problem, 'Invalid rename request' unless data.keys.sort == %w[id name preview] && [true, false].include?(data['preview'])
        return @station.rename(data['id'], data['name'], preview: data['preview'], title: path == '/api/title')
      when '/api/playlist'
        raise Problem, 'Invalid playlist selection' unless data.keys.sort == %w[id name selected]
        @station.select_playlist(data['id'], data['name'], data['selected'])
      when '/api/playlist/skip'
        raise Problem, 'Invalid playlist selection' unless data.keys.sort == %w[id name]
        @station.skip_playlist(data['id'], data['name'])
      when '/api/audio-choice'
        raise Problem, 'Invalid audio choice' unless data.keys.sort == %w[choice id]
        @station.choose_audio(data['id'], data['choice'])
      when '/api/audio-test'
        return @station.run_audio_test(data)
      when '/api/album-choice'
        raise Problem, 'Invalid album choice' unless data.keys.sort == %w[choice id]
        @station.album_lookup(data['id']).choose(data['id'], data['choice'])
      when '/api/movie-search'
        raise Problem, 'Invalid movie search' unless data.keys.sort == %w[id query]
        return @station.movie_search(data['id'], data['query'])
      when '/api/tmdb'
        raise Problem, 'Invalid TMDB request' unless data.keys == ['token']
        @station.configure_tmdb(data['token'], local: local)
        return { configured: @station.tmdb_configured? }
      when '/api/test'
        return @files.write_test(data['path'], data.fetch('kind', 'cd'))
      when '/api/action'
        action = data.fetch('action')
        case action
        when 'shutdown', 'reboot'
          begin
            @station.exclusive { power(action) }
          rescue Problem => e
            @station.journal.log(e.message, nil, 'error')
            raise
          end
        when 'restart'
          raise Problem, 'Use the Windows launcher' if @station.demo || ENV['RIPSTATION_LAUNCHED'] != '1'
          @station.exclusive do
            @exit_code = 20
            Thread.new { sleep 0.4; shutdown }
          end
        else
          @station.command(action, data['drive'], data['kind'])
        end
      else raise NotFound
      end
      { ok: true }
    end

    def restart_needed?(config)
      %w[lan hosts port].any? { |k| config[k] != @boot[k] }
    end

    def power(action)
      raise Problem, 'Power controls disabled' if @station.demo || !@station.settings.current['power']
      label = action == 'shutdown' ? 'Shutdown' : 'Restart'
      flag = action == 'shutdown' ? '/s' : '/r'
      output, code = run_power(flag)
      return if code == 0

      # Ruby can expose only the low byte of Windows error 1271 (247).
      # Never force on exit 247 alone. Require the full code in the diagnostic.
      locked = code == 1271 || (code == 247 && output.match?(/\(1271\)\s*\z/))
      if locked && @station.settings.current.values_at('power', 'force_if_locked').all?
        @station.journal.log("#{label} blocked by locked Windows session (1271) · Retrying once with /f", nil, 'warning')
        label += ' with /f'
        output, code = run_power(flag, '/f')
        return if code == 0
      end

      hint = case code
             when 5, 1314 then 'Check the “Shut down the system” right for the Windows account running RipStation.'
             when 1115, 1190 then 'Windows already has a shutdown in progress or scheduled.'
             end
      detail = output.strip.gsub(/\s+/, ' ')[0, 500]
      context = WindowsProcesses.power_context if defined?(WindowsProcesses)
      message = ["#{label} failed · shutdown.exe exit #{code}", detail, hint, context].compact.reject(&:empty?)
      raise Problem, message.join(' · ')
    rescue SystemCallError => e
      raise Problem, "#{label} could not start shutdown.exe · #{e.message}"
    end

    def run_power(flag, *options)
      exe = File.join(ENV.fetch('SystemRoot'), 'System32', 'shutdown.exe')
      output, status = Open3.capture2e(exe, flag, *options, '/t', '0', binmode: true)
      output.force_encoding('UTF-8')
      unless output.valid_encoding?
        encoding = begin
          Encoding.find("CP#{Windows.oem_code_page}")
        rescue ArgumentError
          Encoding::BINARY
        end
        output.force_encoding(encoding).encode!('UTF-8', invalid: :replace, undef: :replace)
      end
      [output, status.exitstatus || "signal #{status.termsig}"]
    end
  end
end
