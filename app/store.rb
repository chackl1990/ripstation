# frozen_string_literal: true

require 'json'
require_relative 'address_rules'
require 'fileutils'
require 'securerandom'
require 'time'
require_relative 'runtime_log'
require_relative 'job_log'
require_relative 'audio_encoding'
require_relative 'bd3d'
require_relative 'process_config'

module RipStation
  PRODUCT_NAME = 'RipStation'
  VERSION = File.read(File.expand_path('../VERSION', __dir__)).strip
  RELEASE_STAGE = 'ALFA'

  class Problem < StandardError; end
  class Cancelled < Problem; end
  class DriveNotReady < Problem; end

  VIDEO_TYPES = %w[vcd dvd_video bluray_video bluray_3d bluray_uhd].freeze
  TYPES = (%w[cd dvd bluray] + VIDEO_TYPES + %w[audio mixed]).freeze
  DESTINATIONS = (TYPES + VIDEO_TYPES.map { |kind| "#{kind}_mkv" }).freeze
  AUDIO_SPEEDS = [0, 1, 2, 4, 8, 12, 16, 24].freeze
  AUDIO_SEQUENCE = [4, 8, 2, 4, 8, 2].freeze
  AUDIO_SPEED_METHODS = %w[auto standard streaming].freeze
  AUDIO_SETTINGS = %w[audio_passes audio_always audio_speeds audio_metadata audio_speed_methods audio_options].freeze
  DEFAULTS = {
    'name' => PRODUCT_NAME, 'port' => 8080, 'lan' => false, 'hosts' => '', 'trusted_proxies' => '', 'login_whitelist' => '',
    'drives' => [], 'paths' => DESTINATIONS.to_h { |kind| [kind, ''] }.freeze,
    'video_formats' => VIDEO_TYPES.to_h { |kind| [kind, 'iso'] }.freeze, 'sbs' => 'half', 'min_minutes' => 10,
    **BD3D::OPTIONS, 'bd3d_codec' => 'h264', 'bd3d_quality' => 'high', 'bd3d_crf' => 18,
    'bd3d_test' => false, 'bd3d_test_minutes' => 10,
    'format' => 'wav', 'movie_naming' => 'imdb', 'eject_success' => true, 'eject_error' => false,
    'audio_passes' => 5, 'audio_always' => false, 'audio_speeds' => {}.freeze, 'audio_metadata' => true,
    'audio_speed_methods' => {}.freeze, 'audio_options' => AudioEncoding::DEFAULTS,
    **Video2D::OPTIONS, 'uhd_stage_playlist' => true,
    'max_copy_jobs' => 4, 'max_encode_jobs' => 1,
    'retries' => 1, 'timeout' => 300, 'keep_partial' => false, 'power' => false, 'force_if_locked' => true,
    'iso_reader' => 'windows', 'accept_short_iso' => true, 'iso_min_percent' => 95.0, 'keep_failed_iso' => false,
    'monitored_processes' => [].freeze, 'retention' => 30,
    'update_mode' => 'notify', 'update_source' => 'release'
  }.freeze

  class Settings
    MAX_BYTES = 512 * 1024 # Includes paths and arguments for up to 32 programs.
    RETIRED_FIELDS = %w[diagnostics log_path].freeze
    LOCAL_ONLY = %w[lan hosts trusted_proxies port power force_if_locked movie_naming].freeze

    def initialize(home, &process_paths)
      @process_paths = process_paths
      @path = File.join(home, 'config', 'settings.json')
      FileUtils.mkdir_p(File.dirname(@path))
      reload
    end

    # Existing settings, backups and waiting ISO jobs keep their 3D MKV destination.
    def self.migrate_3d(raw)
      formats = raw['video_formats'] if raw.is_a?(Hash)
      return raw unless formats.is_a?(Hash) && formats['bluray_3d'] == 'desktop'
      raw.merge('video_formats' => formats.merge('bluray_3d' => 'mkv'))
    end

    # Keep the more restrictive saved limit when combining two formerly
    # independent job types. Apply the same rule to old settings exports.
    def self.migrate_job_limits(raw)
      legacy = %w[max_makemkv_jobs max_2d_jobs max_3d_jobs]
      return raw unless raw.is_a?(Hash) && raw.keys.intersect?(legacy)
      limits = raw.slice(*legacy, 'max_copy_jobs')
      unless limits.values.all? { |n| n.is_a?(Integer) && n.between?(1, 10) }
        raise Problem, 'Job limits must be whole numbers from 1 to 10'
      end
      migrated = raw.except(*legacy)
      copies = limits.slice('max_makemkv_jobs', 'max_copy_jobs')
      encodes = limits.slice('max_2d_jobs', 'max_3d_jobs')
      migrated['max_copy_jobs'] = copies.values.min unless copies.empty?
      migrated['max_encode_jobs'] = encodes.values.min unless encodes.empty? || migrated.key?('max_encode_jobs')
      migrated
    end

    def reload
      return @current = DEFAULTS unless File.exist?(@path)
      raw = JSON.parse(File.read(@path, encoding: 'UTF-8'))
      migrated = Settings.migrate_job_limits(Settings.migrate_3d(raw))
      legacy = raw.is_a?(Hash) && (raw.keys.intersect?(RETIRED_FIELDS) || legacy_processes?(raw['monitored_processes']))
      if legacy || !migrated.equal?(raw)
        save(migrated.except(*RETIRED_FIELDS))
      else
        @current = validate(raw)
      end
    end

    attr_reader :current, :path

    def legacy_processes?(entries)
      entries.is_a?(Array) && entries.any?(String)
    end

    def validate(raw)
      raise Problem, 'Invalid settings' unless raw.is_a?(Hash) && (raw.keys - DEFAULTS.keys).empty?
      s = DEFAULTS.merge(raw)
      DEFAULTS.each do |k, v|
        valid = case v
                when true, false then [true, false].include?(s[k])
                when Float then s[k].is_a?(Integer) || s[k].is_a?(Float)
                else s[k].is_a?(v.class)
                end
        raise Problem, "Invalid #{k}" unless valid
      end
      raise Problem, 'Invalid station name' unless s['name'].strip.size.between?(1, 50)
      raise Problem, 'Invalid update mode' unless %w[off notify].include?(s['update_mode'])
      raise Problem, 'Invalid update source' unless %w[release prerelease main].include?(s['update_source'])
      raise Problem, 'Invalid ISO reader' unless %w[windows dd].include?(s['iso_reader'])
      threshold = s['iso_min_percent']
      unless threshold.between?(1, 99.99) && threshold.round(2) == threshold
        raise Problem, 'ISO threshold must be 1–99.99% with up to two decimal places'
      end
      AudioEncoding.validate!(s['format'], s['audio_options'])
      raise Problem, 'Choose 3, 5 or 7 audio passes' unless [3, 5, 7].include?(s['audio_passes'])
      s['audio_speeds'].each do |letter, speeds|
        unless letter.is_a?(String) && letter.match?(/\A[A-Z]\z/) && speeds.is_a?(Array) &&
               [1, 6].include?(speeds.size) && speeds.all? { |x| x.is_a?(Integer) && AUDIO_SPEEDS.include?(x) }
          raise Problem, 'Choose a fixed speed or six repeat speeds per drive'
        end
      end
      s['audio_speed_methods'].each do |letter, method|
        unless letter.is_a?(String) && letter.match?(/\A[A-Z]\z/) && AUDIO_SPEED_METHODS.include?(method)
          raise Problem, 'Invalid CD speed command for drive'
        end
      end
      raise Problem, 'Invalid movie naming mode' unless %w[off local tmdb imdb tmdb_imdb].include?(s['movie_naming'])
      raise Problem, 'Invalid side-by-side format' unless %w[half full].include?(s['sbs'])
      BD3D.validate!(s)
      BD3D.validate!(Video2D.encoder(s))
      valid_formats = s['video_formats'].all? do |kind, format|
        (VIDEO_TYPES.include?(kind) && %w[iso mkv].include?(format)) ||
          (kind == 'bluray_3d' && format == 'mkv_2d') ||
          (Video2D::TYPES.include?(kind) && Video2D::MODES.include?(format) &&
           (format != 'mkvmerge' || Video2D::DIRECT_TYPES.include?(kind)))
      end
      raise Problem, 'Invalid video format' unless valid_formats
      s['video_formats'] = DEFAULTS['video_formats'].merge(s['video_formats'])
      if s['bd3d_test'] && s['video_formats']['bluray_3d'] != 'mkv'
        raise Problem, '3D test mode requires 3D Blu-ray output to be MKV'
      end
      entries = s['monitored_processes']
      available = @process_paths.call if @process_paths && legacy_processes?(entries)
      s['monitored_processes'] = ProcessConfig.normalize(entries, available: available || [])
      raise Problem, 'Invalid hostname list' unless s['hosts'].match?(/\A[a-zA-Z0-9., -]*\z/)
      s['trusted_proxies'] = AddressRules.normalize(s['trusted_proxies'])
      s['login_whitelist'] = AddressRules.normalize(s['login_whitelist'])
      { 'port' => 1024..65_535, 'timeout' => 10..3600, 'retries' => 0..10, 'retention' => 1..365,
        'min_minutes' => 0..240, 'bd3d_test_minutes' => 1..240,
        'video2d_test_minutes' => 1..240, 'max_copy_jobs' => 1..10, 'max_encode_jobs' => 1..10 }.each do |k, range|
        raise Problem, "#{k} must be in #{range}" unless range.cover?(s[k])
      end
      letters = s['drives']
      unless letters.uniq == letters && letters.all? { |l| l.is_a?(String) && l.match?(/\A[A-Z]\z/) }
        raise Problem, 'Select optical drive letters A–Z'
      end
      raise Problem, 'Unknown media type' unless (s['paths'].keys - DESTINATIONS).empty?
      paths = s['paths'].dup
      # Carry forward the old ISO destinations only for missing keys.
      # Explicitly clearing a directory must continue to block that output.
      { 'vcd' => 'cd', 'bluray_3d' => 'bluray_video', 'bluray_uhd' => 'bluray_video' }.each do |kind, old|
        paths[kind] = paths[old] if !paths.key?(kind) && paths.key?(old)
      end
      s['paths'] = DEFAULTS['paths'].merge(paths)
      s['paths'].transform_values! do |path|
        path == '' ? '' : Targets.destination(path)
      end
      s
    end

    def save(raw)
      checked = validate(raw)
      temp = @path + '.new'
      File.write(temp, JSON.pretty_generate(checked), mode: 'wb')
      File.rename(temp, @path)
      @current = checked
    end
  end

  module Targets
    module_function

    # A configured path denotes a directory, never a command or an executable.
    def destination(path)
      error = 'Enter an absolute local folder (D:\Rips) or a network share (\\\\nas\media).'
      raise Problem, error unless path.is_a?(String)
      path = path.tr('/', '\\')
      if path.match?(/\A[A-Za-z]:\\/)
        parts = path[3..].split('\\')
      elsif path.start_with?('\\\\')
        parts = path.delete_prefix('\\\\').split('\\')
        raise Problem, error unless parts.size >= 2 && parts.first.match?(/\A[a-zA-Z0-9_-][a-zA-Z0-9._-]*\z/)
      else
        raise Problem, error
      end
      parts.each do |part|
        raise Problem, error if part.empty? || part.match?(/[. ]\z|[:<>|*?"\x00-\x1f]/)
      end
      path
    end

    def clean(value)
      name = value.to_s.gsub(/[<>:"\/\\|?*\x00-\x1f]/, '_').strip[0, 100].sub(/[. ]+\z/, '')
      name = "_#{name}" if name.match?(/\A(con|prn|aux|nul|com\d|lpt\d)(\.|\z)/i)
      name.empty? ? 'Untitled' : name
    end

    def mkv?(cfg, disc)
      cfg.dig('video_formats', disc[:kind]) == 'mkv' || base_view?(cfg, disc) || playlist_2d?(cfg, disc)
    end

    def playlist_2d?(cfg, disc)
      Video2D::MODES.include?(cfg.dig('video_formats', disc[:kind]))
    end

    def base_view?(cfg, disc)
      disc[:kind] == 'bluray_3d' && (cfg.dig('video_formats', 'bluray_3d') == 'mkv_2d' || playlist_2d?(cfg, disc))
    end

    def encode_2d?(cfg, disc)
      cfg.dig('video_formats', disc[:kind]) == 'ffmpeg_encode'
    end

    def encode_3d?(cfg, disc)
      disc[:kind] == 'bluray_3d' && cfg.dig('video_formats', 'bluray_3d') == 'mkv'
    end

    # Only video compression consumes an encode slot. Audio CDs keep one
    # copy slot through extraction, verification and track conversion.
    def pool(cfg, disc)
      encode_2d?(cfg, disc) || encode_3d?(cfg, disc) ? 'max_encode_jobs' : 'max_copy_jobs'
    end

    def preview?(cfg, disc)
      return cfg['video2d_test'] if encode_2d?(cfg, disc)
      disc[:kind] == 'bluray_3d' && !base_view?(cfg, disc) && cfg['bd3d_test']
    end

    def directory(cfg, disc)
      kind = base_view?(cfg, disc) ? 'bluray_video' : disc[:kind]
      key = mkv?(cfg, disc) ? "#{kind}_mkv" : kind
      template = cfg['paths'].fetch(key)
      raise Problem, 'Set a destination in Settings first' if template.empty?
      # Automatic retries must resolve date and time placeholders identically.
      now = disc.fetch(:job_started_at) { Time.now }
      values = { 'LABEL' => clean(disc[:label]), 'DRIVE' => disc[:letter], 'TYPE' => kind,
                 'DATE' => now.strftime('%Y-%m-%d'), 'TIME' => now.strftime('%H-%M-%S'), 'YEAR' => now.year }
      template.gsub(/\{([A-Z]+)\}/) { values.fetch(Regexp.last_match(1)) { raise Problem, 'Unknown path variable' }.to_s }
    end

    def test_write(path, kind = 'cd')
      path = destination(path)
      raise Problem, 'Unknown media type' unless DESTINATIONS.include?(kind)
      raise Problem, 'Write tests require Windows' unless Gem.win_platform?
      media = kind.delete_suffix('_mkv')
      formats = { media => kind == media ? 'iso' : 'mkv' }
      dir = directory({ 'paths' => { kind => path }, 'video_formats' => formats }, { kind: media, label: 'Test', letter: 'X' })
      require_relative 'windows_smb'
      FileUtils.mkdir_p(dir)
      probe_write(dir).merge(free: WindowsSmb.available_bytes(dir), path: dir)
    end

    def probe_write(dir, reader: File)
      probe = File.join(dir, ".ripstation-#{SecureRandom.hex(10)}.tmp")
      sample = SecureRandom.random_bytes(1_048_576)
      created = false
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      File.open(probe, 'wbx') do |f|
        created = true
        f.write(sample)
        f.flush
        f.fsync
      end
      elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
      raise Problem, 'Write test failed. The data read back did not match.' unless reader.binread(probe, sample.size + 1) == sample
      { ok: true, bytes: sample.size, speed: (sample.size / elapsed).round }
    ensure
      File.delete(probe) if created
    end
  end

  class Journal
    def initialize(home, settings)
      @folder = File.join(home, 'logs')
      @history = File.join(home, 'data', 'history.jsonl')
      FileUtils.mkdir_p([@folder, File.dirname(@history)])
      @settings = settings
      @lock = Mutex.new
      @day = nil
      rotate
      reload
    end

    attr_reader :history, :folder

    def daily_files
      Dir.children(@folder).grep(/\A\d{4}-\d\d-\d\d\.jsonl\z/).sort.map { |name| File.join(@folder, name) }
    end

    # Login records never travel in station backups or imported event logs.
    def login_files
      Dir.children(@folder).grep(/\Alogin-\d{4}-\d\d-\d\d\.jsonl\z/).sort.map { |name| File.join(@folder, name) }
    end

    # Lock order for backup, restore and deletion is station, journal, runtime logs.
    def with_files(&block)
      @lock.synchronize { RuntimeLog::LOCK.synchronize(&block) }
    end

    # Called at startup or with the journal locked after replacing files.
    def reload
      @events = []
      @logins = []
      @jobs = []
      @counts = Hash.new(0)
      daily_files.each { |p| read(p) { |row| add(@events, row) } }
      login_files.each do |path|
        next if File.symlink?(path)
        read(path) { |row| add(@logins, row) if valid_login?(row) }
      end
      read(@history) { |row| record(row) }
    end

    def record_login(ip, success:, setup:)
      @lock.synchronize do
        now = Time.now
        rotate(now)
        row = { time: now.iso8601, ip: ip, success: success, setup: setup }
        add(@logins, row)
        path = File.join(@folder, "login-#{@day}.jsonl")
        raise IOError, 'Unexpected login log link' if File.symlink?(path)
        append(path, row)
      end
    rescue SystemCallError, IOError => e
      # An unavailable log must not prevent a sign-in or change its result.
      warn "Could not write the login log (#{e.class})"
    end

    def logins
      @lock.synchronize do
        rotate
        @logins.reverse
      end
    end

    def log(message, drive = nil, level = 'info', limit: 1000)
      row = { time: Time.now.iso8601, drive: drive, message: message.to_s.encode('UTF-8', invalid: :replace, undef: :replace)[0, limit], level: level }
      @lock.synchronize do
        rotate
        add(@events, row)
        append(File.join(@folder, "#{@day}.jsonl"), row)
      end
    end

    def finish(row)
      @lock.synchronize do
        record(row)
        append(@history, row)
      end
    end

    def recent
      @lock.synchronize { @events.reverse }
    end

    def jobs
      @lock.synchronize { @jobs.reverse }
    end

    # Read-only shortcuts into history. Keep completed work out of the
    # runnable queue and never attach its identifiers to the next disc.
    def drive_rips(letters: nil)
      pending = letters&.grep(/\A[A-Z]\z/)
      recent = []
      jobs.each do |job|
        break if pending ? pending.empty? : recent.size >= 10
        letter = job[:drive]
        # Older records only identified the source by its drive letter.
        next unless job.fetch(:drive_rip, true) && /\A[A-Z]\z/.match?(letter)
        next unless job[:log_id] || job[:report_id] || job[:video_report_id]
        next if pending && !pending.delete(letter)
        item = job.slice(:drive, :time, :label, :display_title, :state, :kind, :report_id, :video_report_id,
                         :audio_warning, :size_warning, :stereo_warning, :video_errors, :video_incomplete)
        item[:video_incomplete] = true if job[:video_errors] && job[:message].to_s.include?('.incomplete.mkv')
        id = job[:log_id]
        if id.is_a?(String) && id.start_with?("#{letter}-") && JobLog.available?(@folder, id)
          item[:log_id] = id
        end
        recent << item
      end
      recent
    end

    def counts
      @lock.synchronize { @counts.dup }
    end

    private

    def valid_login?(row)
      return false unless row.is_a?(Hash) && row.keys.sort == %i[ip setup success time]
      return false unless [true, false].include?(row[:success]) && [true, false].include?(row[:setup])
      return false unless row[:time].is_a?(String) && row[:ip].is_a?(String)
      Time.iso8601(row[:time])
      IPAddr.new(row[:ip]).native.to_s == row[:ip]
    rescue ArgumentError, IPAddr::Error
      false
    end

    def rotate(now = Time.now)
      today = now.strftime('%F')
      return if today == @day
      @day = today
      cutoff = (now.to_date - (@settings.current['retention'] - 1)).iso8601
      daily_files.each do |path|
        File.delete(path) if File.basename(path, '.jsonl') < cutoff
      end
      login_files.each do |path|
        File.delete(path) if !File.symlink?(path) && File.basename(path, '.jsonl').delete_prefix('login-') < cutoff
      end
      @logins&.delete_if { |row| row[:time][0, 10] < cutoff }
      RuntimeLog::LOCK.synchronize do
        JobLog.names(@folder).each do |name|
          path = File.join(@folder, name)
          File.delete(path) if !File.symlink?(path) && File.file?(path) && File.mtime(path).strftime('%F') < cutoff
        rescue SystemCallError
          next # A download may still be open on Windows.
        end
      end
    end

    def append(path, row)
      File.open(path, 'ab') { |f| f.write(JSON.generate(row) + "\n") }
    rescue SystemCallError => e
      warn e.message
    end

    def read(path)
      return unless File.file?(path)
      File.foreach(path, encoding: 'UTF-8') do |line|
        yield JSON.parse(line, symbolize_names: true)
      rescue JSON::ParserError
        next # A power loss can truncate the last record.
      end
    end

    def add(rows, row)
      rows << row
      rows.shift if rows.size > 500
    end

    def record(row)
      # Report handles never resolve a path supplied by a browser or backup.
      row = row.merge(report_id: row[:job_id] || SecureRandom.hex(12)) if row[:audio_report]
      row = row.merge(video_report_id: row[:job_id] || SecureRandom.hex(12)) if row[:video_report]
      add(@jobs, row)
      @counts[row[:state]] += 1
    end
  end
end
