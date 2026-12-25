# frozen_string_literal: true

require_relative 'rip'
require_relative 'rip_progress'
require_relative 'demo'
require_relative 'work_folders'
require_relative 'backup'
require_relative 'movies'
require_relative 'audio_comparison'
require_relative 'tool_repair'
require_relative 'process_monitor'
require_relative 'image_drives'
require_relative 'batch_drives'

module RipStation
  class Station
    include ImageDrives
    include BatchDrives

    attr_reader :settings, :journal, :demo, :audio_comparison, :tool_repair, :programs

    def initialize(home, device, tools, interval: 2, autostart: true, repair_tools: false, process_driver: nil)
      @device, @tools, @interval = device, tools, interval
      @demo = device.is_a?(Demo)
      if Gem.win_platform? && !@demo && !process_driver
        require_relative 'windows_processes'
        process_driver = WindowsProcesses.new
      end
      @programs = ProcessMonitor.new(@demo ? nil : process_driver, demo: @demo, &method(:process_warning))
      @settings = Settings.new(home) { @programs.paths }
      @audio_comparison = AudioComparison.new(tools[:ffmpeg], home)
      @movies = Movies.new(home)
      if @demo && @settings.current.equal?(DEFAULTS)
        @settings.save(DEFAULTS.merge('drives' => device.available,
                                      'paths' => DESTINATIONS.to_h { |k| [k, "\\\\nas\\media\\#{k}"] }))
      end
      @journal = Journal.new(home, @settings)
      @tool_repair = ToolRepair.new(home, tools, @journal) if repair_tools && !@demo
      @backup = Backup.new(home, @settings, @journal)
      @lock = Mutex.new
      @batch = IsoQueue.new(home, @settings, @journal)
      @images = {}
      @image_lock = Mutex.new
      @states = {}
      @threads = {}
      @requests = {}
      @resume_discs = {}
      @paused = @drain = @closing = @maintenance = false
      @journal.log(@demo ? 'Simulation started' : 'Station started')
      start if autostart
    end

    def start
      @lock.synchronize do
        return if @started || @closing || !@threads.empty?
        @started = true
        start_batch_worker if @batch.running
        @programs.start(@settings.current['monitored_processes'])
        @tool_repair&.start
        paths = @settings.current['paths']
        # Keep the HTTP server responsive while checking SMB destinations.
        # No worker may create a folder until this one startup pass has ended.
        unless @demo || paths.values.all?(&:empty?)
          @cleanup = Thread.new do
            WorkFolders.new(@journal) { @closing }.clean(paths)
          rescue StandardError => e
            @journal.log("Startup cleanup failed: #{e.message}", nil, 'warning')
          ensure
            @lock.synchronize do
              @cleanup = nil
              reconcile unless @closing
            end
          end
        end
        reconcile
      end
    end

    def available
      @device.available - @lock.synchronize { @images.keys }
    end

    def mounted_drives
      @device.mounted_drives - @lock.synchronize { @images.keys }
    end

    def drive_models
      @lock.synchronize { @states.transform_values { |d| d[:model] }.compact }
    end

    def snapshot
      @lock.synchronize do
        last_rips = @journal.drive_rips(letters: @states.keys).to_h { |job| [job[:drive], job] }
        drives = live_drives.values.map do |d|
          row = d.except(:audio_report, :video_report, :album_lookup, :detected_title, :edited_title, :late_rename,
                         :disc_key, :removed_test, :movie_search, :stereo_titles)
          row[:playlists] = d[:stereo_titles].snapshot if d[:stereo_titles]
          last = last_rips[d[:letter]]
          row[:last_rip] = last if last && !d[:folder] && !d[:mounted] && !@images.key?(d[:letter])
          if (image = @images[d[:letter]])
            row.merge!(mounted: true, image_path: image[:path], auto_eject: image[:created])
          end
          album, choice = d[:album_lookup]&.snapshot
          row[:display_title] = album if album && !row[:output_name]
          row[:media_title] = d[:edited_title] || album || d[:detected_title] || row[:display_title]
          row[:album_choice] = choice if choice
          row
        end
        { drives: drives, paused: @paused, drain: @drain, demo: @demo,
          name: @settings.current['name'], power: @settings.current['power'] && !@demo,
          force_if_locked: @settings.current['force_if_locked'],
          counts: @journal.counts, events: @journal.recent.take(8) }
      end
    end

    def select_playlist(id, name, selected)
      raise Problem, 'Invalid playlist selection' unless [true, false].include?(selected)
      with_playlists(id, name) { |titles| titles.select(name, selected) }
    end

    def skip_playlist(id, name)
      with_playlists(id, name) { |titles| titles.skip(name) }
    end

    private def with_playlists(id, name)
      unless id.is_a?(String) && id.match?(/\A[0-9a-f]{24}\z/) && name.is_a?(String) &&
             name.match?(/\A(?:\d{5}\.mpls(?: · Title \d+)?|DVD title \d+|MakeMKV title \d+)\z/i)
        raise Problem, 'Invalid playlist selection'
      end
      @lock.synchronize do
        row = @states.values.find { |d| d[:job_id] == id && d[:state] == 'running' }
        unless row && row[:stereo_titles] && !row[:publishing] && !@closing && @requests[row[:letter]] != 'cancel'
          raise Problem, 'Playlist selection is closed'
        end
        yield row[:stereo_titles]
      end
    end

    def video_report(id)
      row = @journal.jobs.find { |job| job[:video_report_id] == id }
      raise Problem, 'Video report unavailable' unless row && row[:video_report]
      { text: row[:video_report] }
    end

    def audio_report(id)
      @lock.synchronize do
        row = @states.values.find { |d| d[:report_id] == id } || @journal.jobs.find { |job| job[:report_id] == id }
        raise Problem, 'Audio report unavailable' unless row && row[:audio_report]
        row[:audio_report]
      end
    end

    def album_lookup(id)
      raise Problem, 'Invalid album request' unless id.is_a?(String) && id.match?(/\A[0-9a-f]{24}\z/)
      @lock.synchronize do
        row = @states.values.find { |d| d[:album_lookup]&.status&.fetch(:id) == id }
        raise Problem, 'Album selection is closed' if !row || @closing || @requests[row[:letter]] == 'cancel'
        row[:album_lookup]
      end
    end

    def movie_search(id, query)
      request = Object.new
      @lock.synchronize { movie_target(id)[:movie_search] = request }
      # Never hold the drive lock while waiting for the network.
      matches = if @demo
                  [1998, 2024].map { |year| { name: "Sample Film (#{year})", cast: 'Simulated result' } }
                else
                  @movies.imdb_choices(query)
                end
      @lock.synchronize do
        row = movie_target(id)
        unless row[:movie_search].equal?(request)
          raise Problem, 'A newer search or edit took priority. Reopen the movie picker.'
        end
        row.delete(:movie_search)
        if (first = matches.first)
          movie_title(row, first.fetch(:name), preview: false)
          row[:imdb_matches] = matches
        end
      end
      matches
    end

    def movie_poster(id, key)
      @lock.synchronize do
        matches = movie_target(id)[:imdb_matches]
        raise Problem, 'No matching movie poster' unless matches&.any? { |movie| movie[:poster] == key }
      end
      @movies.poster(key)
    end

    def choose_audio(id, choice)
      raise Problem, 'Choose a WAV version' unless %w[ctdb majority].include?(choice)
      raise Problem, 'Invalid audio request' unless id.is_a?(String) && id.match?(/\A[0-9a-f]{24}\z/)
      @lock.synchronize do
        row = @states.values.find { |d| d.dig(:audio_choice, :id) == id }
        raise Problem, 'This decision is no longer pending' if !row || @closing || @requests[row[:letter]] == 'cancel'
        row.delete(:audio_choice)
        row[:selected_audio] = choice
        @journal.log(choice == 'ctdb' ? 'CTDB repair selected' : 'Bit majority selected', row[:letter])
      end
    end

    def configure(cfg, local: true)
      @lock.synchronize do
        raise Problem, 'Station is stopping' if @closing || @maintenance
        if !local && Settings::LOCAL_ONLY.any? { |key| cfg[key] != @settings.current[key] }
          raise Problem, 'Edit the listener, trusted proxies, power and movie lookup locally on this PC'
        end
        checked = @settings.validate(cfg)
        # Another admin may have added an exemption from the login log while
        # this settings form was open. A missing field means no edit.
        checked['login_whitelist'] = @settings.current['login_whitelist'] unless cfg.key?('login_whitelist')
        # A stale Settings page must not reverse a dashboard switch in another tab.
        old = @settings.current['monitored_processes']
        switches = old.to_h { |entry| [entry['path'].downcase, entry['on']] }
        checked['monitored_processes'].each do |entry|
          entry['on'] = switches.fetch(entry['path'].downcase, entry['on'])
        end
        temporary = (@images.keys | @batch.drive_letters) - @settings.current['drives']
        checked['drives'] -= temporary
        removed = @states.keys - checked['drives'] - temporary
        raise Problem, 'Stop active drives before removing them' if removed.any? { |d| !@states[d][:folder] && busy?(d) }
        @settings.save(checked)
        @programs.update(checked['monitored_processes']) if checked['monitored_processes'] != old
        reconcile
        @journal.log('Settings saved')
      end
    end

    # Apply just this logged address to the latest saved settings. Never accept
    # a CIDR, DNS name or replacement settings document via the log action.
    def whitelist_login(ip)
      @lock.synchronize do
        raise Problem, 'Station is stopping' if @closing || @maintenance
        unless ip.is_a?(String) && @journal.logins.any? { |row| row[:ip] == ip }
          raise Problem, 'Refresh the login log and choose a recorded address'
        end
        current = @settings.current
        entries = current['login_whitelist'].split(', ')
        return if entries.include?(ip)
        @settings.save(current.merge('login_whitelist' => (entries << ip).join(', ')))
      end
    end

    def switch_process(path, on)
      @lock.synchronize do
        raise Problem, 'Station is stopping' if @closing || @maintenance
        entries = @settings.current['monitored_processes']
        entry = entries.find { |item| item['enabled'] && item['path'] == path }
        raise Problem, 'Choose an enabled process' unless entry && [true, false].include?(on)
        return if entry['on'] == on
        changed = entries.map { |item| item == entry ? item.merge('on' => on) : item }
        @settings.save(@settings.current.merge('monitored_processes' => changed))
        @programs.update(changed)
      end
    end

    def export_backup(history:, logs:)
      @lock.synchronize { @journal.with_files { @backup.export(history: history, logs: logs) } }
    end

    def tmdb_configured?
      !@demo && @movies.configured?
    end

    def configure_tmdb(value, local:)
      raise Problem, 'Manage TMDB on the station PC' unless local && !@demo
      @lock.synchronize do
        raise Problem, 'Station is stopping' if @closing || @maintenance
        value.nil? ? @movies.forget_token : @movies.save_token(value)
      end
    end

    def retry_tool(name, local:)
      raise Problem, 'Retry missing tools on the station PC' unless local && @tool_repair
      @lock.synchronize do
        raise Problem, 'Station is stopping' if @closing || @maintenance
        @tool_repair.retry_tool(name)
      end
    end

    def preview_backup(doc, local:)
      while_idle { @backup.preview(doc, local: local) }
    end

    def restore_backup(token, local:)
      while_idle do
        restored = @backup.restore(token, local: local) { reconcile }
        @programs.update(restored['monitored_processes'])
        restored
      end.tap { refresh_completed }
    end

    def delete_records(section, scope)
      @lock.synchronize do
        raise Problem, 'Station is stopping' if @closing || @maintenance
        @journal.with_files { @backup.delete(section, scope) }
      end
      refresh_completed if section == 'history'
    end

    def rename(id, raw, preview:, title: false)
      raise Problem, 'Choose a job' unless id.is_a?(String) && id.match?(/\A[0-9a-f]{24}\z/)
      @lock.synchronize do
        raise Problem, 'Station is stopping' if @closing || @maintenance
        if title && (batch = @batch.jobs.find { |job| job[:id] == id })
          return movie_title(movie_target(id, batch), raw, preview: preview)
        end
        drive = @states.values.find { |d| d[:job_id] == id }
        running = drive && drive[:state] == 'running'
        row = running ? drive : @journal.jobs.find { |job| job[:job_id] == id && job[:state] == 'completed' }
        raise Problem, 'Output no longer available' unless row && row[:suffix]
        audio = %w[audio mixed].include?(row[:kind])
        if title
          raise Problem, 'Choose an active movie or album' unless running && (audio || VIDEO_TYPES.include?(row[:kind]))
          raise Problem, 'Tracks already saved. Rename the folder instead.' if audio && row[:tags_saved]
        end
        name = Output.filename(raw, row[:suffix])
        return { name: name } if preview
        if running
          set_running_name(row, raw, name, title)
        else
          check_folder_idle!(row[:path]) if row[:suffix].empty?
          target = @journal.with_files { RecordFiles.new(@journal).rename(row, name, demo: @demo) }
          name = target.split(%r{[/\\]}).last
          drive&.merge!(path: target, output_name: name, display_title: name)
        end
        { name: name, pending: !!running }
      end
    end

    def command(action, letter = nil, kind = nil)
      @lock.synchronize do
        raise Problem, 'Station is stopping' if @closing || @maintenance
        case action
        when 'pause', 'resume'
          @paused = action == 'pause'
          @journal.log(@paused ? 'New jobs paused' : 'Monitoring resumed')
        when 'cancel_all'
          @states.each_key { |d| @requests[d] = 'cancel' if @states[d][:state] == 'running' }
        when 'eject_all'
          @states.each { |d, row| @requests[d] = 'eject' unless busy?(d) || row[:folder] || row[:mounted] || @images.key?(d) || @batch.drive_job(d) }
        when 'drain'
          raise Problem, 'An update is pending' if @updating
          raise Problem, 'Power controls disabled' unless @settings.current['power'] && !@demo
          raise Problem, 'No active jobs' unless @drain || any_busy?
          @drain = !@drain
          @journal.log(@drain ? 'Shutdown scheduled after current jobs' : 'Shutdown cancelled')
        else
          raise Problem, 'Drive not monitored' unless @states.key?(letter)
          raise Problem, 'Manage this folder in Jobs' if @states[letter][:folder] && action != 'cancel'
          case action
          when 'insert'
            raise Problem, 'Simulation only' unless @demo
            @device.insert(letter, kind)
          when 'cancel'
            raise Problem, 'No active job' unless @states[letter][:state] == 'running'
            @requests[letter] = 'cancel'
            @batch.find(@states[letter][:batch_id])[:cancel] = true if @states[letter][:batch_id]
          when 'retry', 'eject'
            raise Problem, 'An update is pending' if action == 'retry' && @updating
            if action == 'retry' && @states[letter][:tracks_retained]
              raise Problem, 'Tracks already encoded. See Details for the finished album folder.'
            end
            raise Problem, 'Use Eject ISO for virtual drives' if action == 'eject' && (@states[letter][:mounted] || @images[letter])
            raise Problem, 'ISO eject in progress' if @image_action == letter
            raise Problem, 'Manage this ISO in Jobs' if @images[letter]&.dig(:batch_id)
            raise Problem, 'Manage pending drive tests in Jobs' if @batch.drive_job(letter)
            raise Problem, 'Drive busy' if busy?(letter)
            @requests[letter] = action
          else
            raise Problem, 'Unknown action'
          end
        end
      end
    end

    def run_audio_test(data)
      @lock.synchronize do
        raise Problem, 'Station is stopping' if @closing || @maintenance || @updating
        raise Problem, 'An audio test is already running' if @testing
        @testing = true
      end
      begin
        @audio_comparison.run(data)
      ensure
        @lock.synchronize { @testing = false }
      end
    end

    # Reserve the queue under the same lock used to start a drive. Existing
    # jobs can still be controlled and finish normally during preparation.
    def reserve_update
      @lock.synchronize do
        raise Problem, 'Cancel scheduled shutdown first' if @drain
        raise Problem, 'Station is stopping' if @closing || @maintenance || @updating
        @updating = true
      end
    end

    def cancel_update
      @lock.synchronize { @updating = false }
    end

    def update_idle?
      @lock.synchronize { ready_to_update? }
    end

    def commit_update
      @lock.synchronize do
        return false unless ready_to_update?
        # A mounted image or a disc left in the tray must not be ripped again.
        yield({ paused: @paused, discs: @states.transform_values { |d| d[:disc_key] }.compact })
        @maintenance = true
      end
    end

    def resume_after_update(state)
      @paused = state['paused'] == true
      @resume_discs = state.fetch('discs')
    end

    def exclusive
      @lock.synchronize do
        raise Problem, 'An update is pending' if @updating
        raise Problem, 'Finish or cancel active jobs first' if any_busy? || @maintenance || @closing
        @maintenance = true
      end
      begin
        yield
      rescue StandardError
        @lock.synchronize { @maintenance = false }
        raise
      end
    end

    def shutdown_due?
      @lock.synchronize do
        return false unless @drain && !any_busy? && !@maintenance
        @drain = false
        @paused = true
        @settings.current['power']
      end
    end

    def stop
      threads = @lock.synchronize do
        @closing = true
        [*@threads.values, @cleanup, @batch_thread].compact
      end
      @programs.stop
      @tool_repair&.stop
      threads.each(&:join)
      release_pending_mounts
    end

    private

    def process_warning(message, always = false)
      @lock.synchronize do
        drives = @states.keys.select { |letter| busy?(letter) }
        drives.each { |letter| @journal.log(message, letter, 'warning') }
        @journal.log(message, nil, 'warning') if always && drives.empty?
        !drives.empty?
      end
    end

    def refresh_completed
      @lock.synchronize do
        ids = @journal.jobs.map { |job| job[:job_id] }
        reports = @journal.jobs.map { |job| job[:report_id] }
        @states.each_value do |d|
          d.delete(:job_id) if d[:state] == 'completed' && !ids.include?(d[:job_id])
          d.delete(:video_report_id) unless d[:job_id]
          unless d[:state] == 'running' || reports.include?(d[:report_id])
            d.delete(:report_id)
            d.delete(:audio_report)
          end
        end
      end
    end

    # Keep the drive busy until a browser selects a version. No timeout,
    # automatic ejection or power action may decide on the user's behalf.
    def await_audio_choice(letter, comparison, cancel)
      row = @lock.synchronize do
        @journal.log('Two WAV versions available. Choose one on the dashboard.', letter, 'warning')
        @states.fetch(letter).merge!(phase: 'Choose audio version', audio_choice: comparison.merge(id: SecureRandom.hex(12)),
                                      speed: 0, eta: nil)
      end
      loop do
        raise Cancelled, 'Cancelled by operator' if cancel.call
        choice = @lock.synchronize { row.delete(:selected_audio) }
        return choice if choice
        sleep 0.2
      end
    ensure
      @lock.synchronize { row&.delete(:audio_choice) }
    end

    # A queue ID survives mounting and the handoff to a drive. Resolve it
    # under the lock both before and after the network request.
    def movie_target(id, batch = @batch.jobs.find { |job| job[:id] == id })
      closed = 'This movie selection is closed'
      raise Problem, closed if !id || @closing || @maintenance
      if batch
        raise Problem, closed if batch[:cancel] || batch[:error]
        return batch if %w[waiting mounting queued].include?(batch[:state])
        row = @states[batch[:letter]]
        unless batch[:state] == 'running' && row && row[:batch_id] == id && row[:job_id] == batch[:job_id]
          raise Problem, closed
        end
      else
        row = @states.values.find { |d| d[:job_id] == id }
      end
      raise Problem, closed unless row && VIDEO_TYPES.include?(row[:kind]) && busy?(row[:letter]) && @requests[row[:letter]] != 'cancel'
      row
    end

    def movie_title(row, raw, preview:)
      running = row[:state] == 'running'
      suffix = running ? row.fetch(:suffix) : @batch.title_suffix(row)
      name = Output.filename(raw, suffix)
      return { name: name } if preview
      if running
        set_running_name(row, raw, name, true)
      else
        @batch.save_title(row, Output.title(raw, suffix))
      end
      { name: name, pending: true }
    end

    def set_running_name(row, raw, name, title)
      raise Problem, 'Job cancelled' if @requests[row[:letter]] == 'cancel'
      edited = Output.title(raw, row[:suffix]) if title
      batch = @batch.find(row[:batch_id]) if row[:batch_id]
      @batch.save_title(batch, edited || raw) if batch && batch[:state] == 'running'
      row.delete(:movie_search)
      row[:edited_title] = edited if title
      select_name(row, name)
      # A folder-only rename must leave an edited album title intact.
      keep_title = title || %w[audio mixed].include?(row[:kind])
      row[:display_title] = keep_title && row[:edited_title] ? row[:edited_title] : name
      row[:late_rename] = true if row[:publishing]
    end

    def select_name(row, name)
      row[:output_name] = name
      row[:path] = Output.with_name(row[:path], name) if row[:path] && !row[:path].end_with?('.partial')
    end

    def check_folder_idle!(path)
      folder = path.tr('\\', '/').downcase + '/'
      in_use = @states.values.any? do |other|
        busy?(other[:letter]) && (other[:directory].to_s.tr('\\', '/').downcase + '/').start_with?(folder)
      end
      raise Problem, 'A job is using this folder' if in_use
    end

    def identify_movie(disc, cfg)
      return if @demo || cfg['movie_naming'] == 'off' || !VIDEO_TYPES.include?(disc[:kind])
      letter = disc[:letter]
      @lock.synchronize do
        row = @states.fetch(letter)
        row[:phase] = 'Identifying movie'
      end
      result = @movies.identify(disc, cfg['movie_naming']) do |local_title|
        @lock.synchronize do
          row = @states.fetch(letter)
          row[:detected_title] = local_title
          row[:display_title] = local_title unless row[:output_name] || row[:edited_title]
        end
      end
      @journal.log(result[:notice], letter, 'warning') if result[:notice]
      @lock.synchronize do
        row = @states.fetch(letter)
        row[:detected_title] = result[:name] if result[:name]
        row[:imdb_matches] ||= result[:imdb] if result[:imdb]
        row[:display_title] = result[:name] if result[:name] && !row[:output_name] && !row[:edited_title]
        titles = result.fetch(:suggestions, []).filter_map do |title|
          Output.filename(title, row[:suffix])
        rescue Problem
          nil
        end
        row[:suggestions] = titles.uniq unless titles.empty?
        # A manual edit during an online search always wins.
        if result[:name] && !row[:output_name]
          select_name(row, Output.filename(result[:name], row[:suffix]))
          @journal.log("#{result[:source]} · #{row[:output_name]}", letter)
        end
      end
    rescue Problem
      @journal.log('Unusable movie title. Keeping the disc name.', letter, 'warning')
    end

    def while_idle(&block)
      @lock.synchronize do
        if @closing || @maintenance || @updating || @cleanup || @drain || any_busy?
          raise Problem, 'Wait for an idle station before importing a backup'
        end
        @journal.with_files(&block)
      end
    end

    def busy?(letter)
      @states[letter][:state] == 'running'
    end

    def ready_to_update?
      @updating && !@maintenance && !@closing && !any_busy? && !@testing && !@cleanup &&
        !@tool_repair&.status&.value?('repairing')
    end

    def any_busy?
      !!@image_action || @batch.jobs.any? { |j| %w[mounting ejecting].include?(j[:state]) } || @states.keys.any? { |l| busy?(l) }
    end

    def reconcile
      letters = @settings.current['drives'] | @images.keys | @batch.drive_letters
      @states.select! { |d, row| row[:folder] || letters.include?(d) }
      @requests.select! { |d, _| @states.key?(d) }
      letters.sort.each do |letter|
        @states[letter] ||= { letter: letter, state: 'checking' }
        next if @cleanup || @threads[letter]&.alive?
        @threads[letter] = Thread.new { monitor(letter) }
      end
    end

    INSERT_SECONDS = 10
    ACCESS_RETRIES = 10

    # A drive can report a new medium before Windows can open its filesystem.
    # Keep waiting outside both the station lock and the device handle.
    def probe_drive(letter, settled, seen)
      interrupted = -> { @lock.synchronize { @closing || !@states.key?(letter) || @requests.key?(letter) || @images.key?(letter) } }
      retries = 0
      inserting = false
      loop do
        begin
          model, disc, pending = @device.probe(letter) { |counter| counter == settled }
          if pending
            inserting = true
            settled = pending
            phase = 'Reading disc'
          else
            raise DriveNotReady, 'Disc not ready' if inserting && (!disc || disc[:uncertain])
            return [model, disc, disc && settled]
          end
        rescue DriveNotReady, SystemCallError, IOError => e
          raise if (seen && !inserting) || retries >= ACCESS_RETRIES
          retries += 1
          phase = "Disc access retry #{retries} of #{ACCESS_RETRIES}"
          @journal.log("#{e.message} · #{phase} in #{INSERT_SECONDS} seconds", letter, 'warning')
        end
        return unless wait_for_drive(letter, phase, interrupted, INSERT_SECONDS)
      end
    end

    def monitor(letter)
      seen = nil
      previous = nil
      monitored_image = nil
      settled = nil
      loop do
        request, image = @lock.synchronize do
          unless @states.key?(letter) && !@closing
            @threads.delete(letter)
            return
          end
          [@requests.delete(letter), @images[letter]]
        end
        # Windows can reuse the same letter between polls, even when the
        # user immediately mounts the very same file for a second rip.
        unless monitored_image.equal?(image)
          monitored_image = image
          seen = previous = settled = nil
        end
        begin
          if request == 'eject'
            @device.eject(letter)
            seen = settled = nil
            @journal.log('Tray opened', letter)
          end
          if image && !@device.drive_present?(letter)
            @lock.synchronize do
              remove_image(letter, 'ISO unmounted in Windows') if @images[letter].equal?(image) && @image_action != letter
            end
            sleep @interval
            next
          end
          if image
            model, disc = @device.probe(letter)
          else
            reading = probe_drive(letter, settled, seen)
            next unless reading
            model, disc, settled = reading
            disc = disc.merge(settled: true) if settled
          end
          cfg = @lock.synchronize do
            next unless @states.key?(letter) && @images[letter].equal?(image)
            next if @image_action == letter || (@image_action == :mount && disc&.dig(:mounted))
            direct = @batch.drive_job(letter)
            batch = direct || (image&.dig(:batch_id) && @batch.find(image[:batch_id]))
            next if batch && !direct && (batch[:state] != 'queued' || batch[:error] || batch[:cancel])
            next if image&.dig(:eject_failed)
            base = { letter: letter, model: model }
            base[:batch_id] = batch[:id] if batch
            if direct && quality_key(disc) != direct[:disc_key]
              if !@batch.running || @paused
                @states[letter] = base.merge(state: 'ready', message: 'Waiting for the selected video disc')
                next
              end
              message = 'Quality test disc missing or changed. Select the drive again.'
              seen = disc&.dig(:id)
              previous = @states[letter] = { letter: letter, model: model, state: 'failed', message: message }
              fail_drive_tests(direct, message)
              next
            end
            removed = @states[letter].delete(:removed_test)
            resumed = @resume_discs.delete(letter)
            if disc.nil?
              seen = nil
              if batch
                batch[:error] = 'Mounted ISO is not readable' if clock - image[:attached] > 30
                @states[letter] = base.merge(state: 'checking')
              else
                @states[letter] = base.merge(state: 'empty')
              end
              next
            end
            disc = disc.merge(mounted: true, image_path: image[:path]) if image
            if !direct && !removed && seen == disc[:id] && request != 'retry'
              # A transient I/O failure must not replay a completed job.
              @states[letter] = previous if previous && @states[letter][:state] == 'offline'
              next
            end
            seen = nil
            row = base.merge(disc.slice(:label, :kind, :size, :mounted)).merge(state: 'ready', percent: 0, bytes: 0)
            @states[letter] = row
            if direct
              # Reserve this disc even while paused. Removing the last test
              # must not silently start a normal full-length rip.
              seen = disc[:id]
              row[:message] = 'Waiting for quality test'
              previous = row
            elsif removed && request != 'retry' && removed == quality_key(disc)
              seen = disc[:id]
              previous = row.merge!(state: 'skipped', disc_key: removed, preview: true, message: 'Quality tests removed')
              next
            elsif resumed && resumed == Digest::SHA256.hexdigest(JSON.generate(disc[:id]))
              seen = disc[:id]
              previous = row.merge!(state: 'skipped', disc_key: resumed, after_update: true,
                                    message: 'Already processed before the update')
              next
            end
            next if @paused || @drain || @updating || @closing || @maintenance || @requests[letter] == 'eject'
            next if batch && !@batch.running
            if batch && @batch.delay.positive?
              row[:message] = 'Waiting for next job'
              next
            end
            next if direct && !next_batch_job.equal?(direct)
            settings = batch ? @batch.config(batch, disc[:kind]) : @settings.current
            disc = disc.merge(batch_id: batch[:id]) if batch
            pool = row[:pool] = Targets.pool(settings, disc)
            if !pool_available?(pool)
              row[:message] = pool == 'max_encode_jobs' ? 'Waiting for an encode slot' : 'Waiting for a copy slot'
              next
            end
            if (tool = @tool_repair&.waiting_for(disc, settings))
              row[:message] = "Preparing #{tool}"
              next
            end
            seen = disc[:id]
            row[:disc_key] = Digest::SHA256.hexdigest(JSON.generate(seen))
            disc = begin_rip(row, disc.merge(model: model), settings, batch)
            settings
          end
          if cfg
            process(disc, cfg)
            previous = @lock.synchronize { @states[letter]&.dup }
          end
        rescue StandardError => e
          @lock.synchronize do
            if (row = @states[letter]) && @images[letter].equal?(image) && @image_action != letter
              direct = @batch.drive_job(letter)
              if direct && (direct[:state] == 'running' || (@batch.running && !@paused))
                fail_drive_tests(direct, e.message)
                next unless @states.key?(letter)
              elsif row[:message] != e.message
                @journal.log(e.message, letter, 'error')
              end
              if image&.dig(:batch_id)
                job = @batch.find(image[:batch_id])
                job[:error] = e.message
                job[:state] = 'queued'
              end
              @states[letter] = { letter: letter, state: 'offline', message: e.message }
            end
          end
        end
        sleep @interval
      end
    end

    # Reserve the slot and publish the same controls for every source type.
    # Called with the station lock held, before the first read.
    def begin_rip(row, disc, settings, batch)
      letter = disc.fetch(:letter)
      disc = disc.merge(job_started_at: Time.now)
      row.merge!(state: 'running', phase: 'Starting', started: disc[:job_started_at].iso8601,
                 mkv: Targets.mkv?(settings, disc), preview: Targets.preview?(settings, disc))
      row[:base_view] = true if Targets.base_view?(settings, disc)
      row[:stereo_profile] = BD3D.profile(settings) if Targets.encode_3d?(settings, disc)
      flat = Targets.playlist_2d?(settings, disc)
      row[:stereo_profile] = Video2D.profile(settings, disc) if flat
      row[:test_minutes] = settings[flat ? 'video2d_test_minutes' : 'bd3d_test_minutes'] if row[:preview]
      row.delete(:video_report_id)
      row.merge!(job_id: SecureRandom.hex(12), suffix: Output.suffix(settings, disc))
      row[:log_id] = "#{letter}-#{SecureRandom.hex(12)}"
      disc = disc.merge(log_id: row[:log_id])
      if batch
        name = batch[:options]['name']
        set_running_name(row, name, Output.filename(name, row[:suffix]), true) unless name.empty?
        # Carry an open picker across the handoff, after applying any earlier title.
        %i[movie_search imdb_matches].each do |field|
          row[field] = batch.delete(field) if batch.key?(field) && VIDEO_TYPES.include?(disc[:kind])
        end
        batch.merge!(state: 'running', letter: letter, kind: disc[:kind], job_id: row[:job_id], log_id: row[:log_id])
        @batch.save
      end
      disc
    end

    # Automation and the audio output format use live settings. Other job
    # settings, including the destination, stay fixed through automatic retries.
    def automation
      @lock.synchronize { @settings.current }
    end

    def wait_for_drive(letter, phase, cancel, seconds = Task::RETRY_SECONDS)
      deadline = clock + seconds
      loop do
        return false if cancel.call
        remaining = deadline - clock
        return true unless remaining.positive?
        @lock.synchronize do
          row = @states[letter]
          return false unless row
          countdown = "#{phase} in #{remaining.ceil}s"
          if row[:state] == 'running'
            row.merge!(phase: countdown, speed: 0, eta: nil)
          else
            @states[letter] = row.slice(:letter, :model, :batch_id).merge(state: 'checking', message: countdown)
          end
        end
        sleep [remaining, 0.25].min
      end
    end

    def confirm_disc!(disc)
      current = @device.probe(disc[:letter]).last
      raise DriveNotReady, 'Disc missing or changed before starting' if !current || current[:uncertain]
      raise Conflict, 'Disc missing or changed before starting' if disc[:uncertain] || current.fetch(:id) != disc[:id]
    rescue SystemCallError, IOError => e
      raise DriveNotReady, e.message
    end

    # Only retry a failed initial open. Once a tool is reading the disc,
    # its normal job, title and network recovery policies take over.
    def start_copy(disc, cfg, cancel, log, job_log, first:)
      letter = disc[:letter]
      physical = !disc[:folder] && !disc[:mounted]
      if first && disc[:folder]
        raise Conflict, 'Movie folder missing or changed. Check the source path.' unless same_disc?(disc)
      elsif first && disc[:mounted]
        raise Cancelled, 'Cancelled by operator' unless wait_for_drive(letter, 'Starting', cancel)
        raise Conflict, 'Disc missing or changed before starting' unless same_disc?(disc)
      elsif first && !disc[:settled]
        raise Cancelled, 'Cancelled by operator' unless wait_for_drive(letter, 'Starting', cancel, INSERT_SECONDS)
      end

      identified = false
      retries = 0
      begin
        raise Cancelled, 'Cancelled by operator' if cancel.call
        confirm_disc!(disc) if first && physical
        raise Cancelled, 'Cancelled by operator' if cancel.call
        identify_movie(disc, cfg) if first && !identified
        identified = true
        raise Cancelled, 'Cancelled by operator' if cancel.call
        verify_image!(disc) if disc[:image_path]
        attempt_copy(disc, cfg, cancel, log, job_log)
      rescue DriveNotReady => e
        raise unless first && physical
        raise Conflict, e.message if retries >= ACCESS_RETRIES
        retries += 1
        phase = "Disc access retry #{retries} of #{ACCESS_RETRIES}"
        log.call("#{e.message} · #{phase} in #{INSERT_SECONDS} seconds")
        raise Cancelled, 'Cancelled by operator' unless wait_for_drive(letter, phase, cancel, INSERT_SECONDS)
        retry
      end
    end

    def process(disc, cfg)
      letter = disc[:letter]
      began = clock
      cancel = -> { @lock.synchronize { @closing || @requests[letter] == 'cancel' } }
      job_log = JobLog.new(@journal.folder, disc.fetch(:log_id))
      log = lambda do |msg|
        job_log.write(msg)
        @journal.log(msg, letter)
      end
      location = disc[:folder] ? letter : "Drive #{letter}:"
      source = disc[:folder] || disc[:image_path] || disc[:model]
      job_log.write("#{location} · #{disc[:kind]} · #{source} · #{job_log.id}")
      job_log.write(BD3D.profile(cfg)) if Targets.encode_3d?(cfg, disc)
      job_log.write(Video2D.profile(cfg, disc)) if Targets.playlist_2d?(cfg, disc)
      log.call("Started #{disc[:label]}")
      preview = Targets.preview?(cfg, disc)
      attempt = 0
      begin
        result = start_copy(disc, cfg, cancel, log, job_log, first: attempt.zero?)
      rescue EncoderError => e
        level = 'error'
        result = { state: 'failed', message: e.message }
      rescue Conflict, Cancelled, NetworkCopyFailed => e
        result = { state: e.is_a?(Cancelled) ? 'cancelled' : 'failed', message: e.message }
      rescue StandardError => e
        @journal.log(e.message, letter, 'error')
        job_log.write(e.message)
        limit = automation['retries']
        if !preview && attempt < limit && !cancel.call
          attempt += 1
          phase = "Retry #{attempt} of #{limit}"
          log.call("#{phase} in #{Task::RETRY_SECONDS} seconds")
          if wait_for_drive(letter, phase, cancel) && same_disc?(disc) && !cancel.call && attempt <= automation['retries']
            retry
          end
        end
        result = { state: cancel.call ? 'cancelled' : 'failed', message: e.message }
      end
      success = %w[completed skipped].include?(result[:state])
      level ||= success && !result[:size_warning] && !result[:audio_warning] && !result[:stereo_warning] ? 'success' : 'warning'
      @journal.log(result[:message], letter, level)
      image = @lock.synchronize { @images[letter] }
      batch = image&.dig(:batch_id)
      direct = disc[:batch_id] && !batch
      complete = success && !result[:video_incomplete]
      ejected = !direct && image&.fetch(:created) && !image[:replaced] && (batch || (complete && !cancel.call)) &&
                eject_completed_image(letter, image)
      eject = complete ? 'eject_success' : 'eject_error'
      if !preview && !disc[:mounted] && !disc[:folder] && !cancel.call && automation[eject] && same_disc?(disc)
        begin
          # Probing a busy drive can take time. Honor changes during the probe.
          @device.eject(letter) if !cancel.call && automation[eject]
        rescue StandardError => e
          @journal.log(e.message, letter, 'error')
        end
      end
      @lock.synchronize do
        row = @states.fetch(letter)
        apply_late_rename(row, result) if row.delete(:late_rename) && success && result[:path]
        result.delete(:title_prefix)
        result.delete(:title_tag)
        video_report = result.delete(:video_report)
        row[:video_report_id] = row[:job_id] if video_report
        row.merge!(result).merge!(speed: 0, eta: nil, phase: nil)
        row.delete(:imdb_matches)
        row.delete(:publishing)
        row.delete(:stereo_titles)
        if success && row[:job_id] && row[:path]
          row[:output_name] = row[:path].split(%r{[/\\]}).last
        else
          row.delete(:job_id)
        end
        row[:percent] = result.fetch(:percent, 100) if success && !result[:size_warning]
        @requests.delete(letter) if @requests[letter] == 'cancel'
        outcome = row[:video_incomplete] ? 'incomplete' : row[:state]
        job_log.write([outcome, row[:message], row[:path]].compact.join(' · '))
        job = row.slice(:log_id, :label, :display_title, :kind, :state, :message, :path, :bytes, :size,
                        :size_warning, :stereo_warning, :video_errors, :video_incomplete, :audio_report, :audio_warning)
        job[:video_report] = video_report if video_report
        job[:drive_rip] = !disc[:batch_id] && !disc[:folder] && !disc[:mounted]
        job.merge!(row.slice(:job_id, :suffix, :suggestions)) if row[:job_id]
        @journal.finish(job.merge(
          drive: letter, time: Time.now.iso8601, duration: (clock - began).round(1)))
        if direct
          finish_batch_job(@batch.find(row.delete(:batch_id)), job)
          reconcile unless @closing || disc[:folder]
        elsif batch
          finish_batch_image(letter, image, job, ejected || !image[:created] || image[:replaced])
        elsif ejected
          remove_image(letter, 'ISO ejected after successful rip')
        end
        remove_image(letter, 'Stopped monitoring the replaced ISO') if !batch && image&.dig(:replaced)
      end
    end

    # A name can still change while Windows moves the output or ejects the
    # disc. Never retry extraction or discard a good copy over a rename.
    def apply_late_rename(row, result)
      source = result.fetch(:path)
      check_folder_idle!(source) if row[:suffix].empty?
      result[:path] = Output.rename_existing(source, row.fetch(:output_name), row.fetch(:suffix), result[:bytes], demo: @demo)
      if result[:title_prefix]
        Output.name_titles(result[:path], row[:output_name], previous: result[:title_prefix], tag: result.fetch(:title_tag, ''))
      end
    rescue SystemCallError, Problem => e
      source = result[:path]
      row[:display_title] = source.split(%r{[/\\]}).last
      result[:message] += ' · Rename failed. Use History to try again.'
      @journal.log("Rename failed · Output kept at #{source} · #{e.message}", row[:letter], 'warning')
    end

    def same_disc?(disc)
      if disc[:folder]
        return DiscFolders.source(disc[:folder], demo: @demo)[:folder_kind] == disc[:kind]
      end
      current = @device.probe(disc[:letter]).last
      current && !current[:uncertain] && !disc[:uncertain] && current.fetch(:id) == disc[:id]
    rescue StandardError
      false
    end

    def clock
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    # Called under the station lock by both the dashboard and the job queue.
    def live_drives
      now = clock
      @states.transform_values do |row|
        timer = row[:timer]
        timer ? row.except(:timer).merge(timer.snapshot(now)) : row
      end
    end

    def attempt_copy(disc, cfg, cancel, log, job_log)
      directory = Targets.directory(cfg, disc)
      timer = RipProgress.new
      final_name = lambda do
        @lock.synchronize do
          row = @states.fetch(disc[:letter])
          row[:publishing] = true
          row.delete(:late_rename)
          row[:output_name]
        end
      end
      album_title = lambda do |seal: false, expected: nil|
        @lock.synchronize do
          row = @states.fetch(disc[:letter])
          current = row[:edited_title]
          # A last edit either triggers another encode or arrives after all
          # tracks are sealed. It must never affect just part of an album.
          row[:tags_saved] = true if seal && current == expected
          current
        end
      end
      update = lambda do |values|
        @lock.synchronize do
          row = @states.fetch(disc[:letter])
          timer.update(values, clock)
          row[:timer] = timer
          row[:detected_title] = values[:display_title] if values[:display_title]
          values.delete(:display_title) if row[:output_name]
          row.merge!(values)
          row[:report_id] = row[:job_id] if values[:audio_report]
          select_name(row, row[:output_name]) if values[:path] && row[:output_name]
        end
      end
      update.call(bytes: 0, percent: 0, phase: 'Starting', speed: 0, eta: nil, publishing: false, directory: directory)
      if @demo
        result = @device.run(disc, cfg, cancel, &update)
        name = final_name.call
        result[:path] = Output.with_name(result[:path], name) if name
        return result
      end
      if cfg['audio_metadata'] && %w[audio mixed].include?(disc[:kind])
        lookup = AlbumLookup.new
        @lock.synchronize { @states.fetch(disc[:letter])[:album_lookup] = lookup }
      end
      # The first CD pass and the first network ISO section check the drive
      # again just before reading. Later checks keep their own recovery rules.
      opening = !disc[:mounted] && !disc[:folder]
      check_disc = lambda do
        next same_disc?(disc) unless opening
        opening = false
        confirm_disc!(disc)
        true
      end
      Task.new(@tools, disc, cfg, cancel, log, job_log: job_log, select_titles: true, same_disc: check_disc, album_lookup: lookup,
               automation: method(:automation), final_name: final_name, album_title: album_title, audio_drive: @device,
               choose_audio: ->(comparison) { await_audio_choice(disc[:letter], comparison, cancel) }, &update).run
    ensure
      @lock.synchronize { @states[disc[:letter]]&.delete(:timer) }
      if lookup
        @lock.synchronize do
          row = @states.fetch(disc[:letter])
          row.delete(:album_lookup)
          album, = lookup.snapshot
          row[:display_title] = album if album && !row[:output_name]
        end
      end
    end
  end
end
