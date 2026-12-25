# frozen_string_literal: true

require 'digest'
require_relative 'record_files'

module RipStation
  # Only the versioned export format is accepted. Partial settings objects
  # must never fill omitted values with defaults during a full restore.
  module BackupFormat
    LIMIT = 64 * 1024 * 1024
    JOB_FIELDS = %w[time drive label kind state message duration].freeze
    JOB_STATES = %w[completed failed skipped cancelled external].freeze
    LEVELS = %w[info debug success warning error].freeze
    module_function

    def encode(data)
      header = { 'format' => 'RipStation', 'schema' => 1, 'version' => VERSION, 'exported_at' => Time.now.iso8601 }
      text = JSON.pretty_generate(header.merge(data))
      raise Problem, 'Backup exceeds 64 MiB. Export fewer records.' if text.bytesize > LIMIT
      text
    end

    def validate(doc, settings)
      object!(doc, %w[format schema version exported_at settings], %w[history logs])
      unless doc['format'] == 'RipStation' && doc['schema'].eql?(1) &&
             doc['version'].is_a?(String) && doc['version'].match?(/\A\d+\.\d+\.\d+(?:-[0-9A-Za-z]+(?:[.-][0-9A-Za-z]+)*)?\z/)
        raise Problem, 'Unsupported RipStation backup format'
      end
      timestamp!(doc['exported_at'])
      cfg = Settings.migrate_job_limits(doc.fetch('settings'))
      # Only preserve settings that did not exist in this backup version.
      newer = case doc['version']
              when /\A3\.3\./ then AUDIO_SETTINGS
              when '3.4.0' then %w[audio_speed_methods audio_options]
              when /\A3\.4\./ then %w[audio_options]
              else []
              end
      # Version numbers restarted at 0.0.1 after the original 3.x series.
      if doc['version'].start_with?('3.') && Gem::Version.new(doc['version']) < Gem::Version.new('3.5.2')
        cfg = cfg.except(*Settings::RETIRED_FIELDS) if cfg.is_a?(Hash)
        newer = newer + %w[monitored_processes]
      end
      # Some backups predate update preferences but carry the same 0.0.1 version.
      newer += %w[update_mode update_source max_encode_jobs max_copy_jobs bd3d_test_minutes]
      newer += %w[force_if_locked trusted_proxies login_whitelist bd3d_memory_gb]
      newer += Video2D::OPTIONS.keys
      newer += %w[iso_reader iso_min_percent uhd_stage_playlist]
      # Backups made before hardware encoding describe a CPU encode.
      cfg = BD3D::OPTIONS.merge(cfg) if cfg.is_a?(Hash) && (cfg.keys & BD3D::OPTIONS.keys).empty?
      cfg = BD3D::OPTIONS.slice('bd3d_qsv_compat', 'bd3d_half_suffix', 'bd3d_suffix').merge(cfg) if cfg.is_a?(Hash)
      object!(cfg, DEFAULTS.keys - newer, newer)
      cfg = settings.current.slice(*newer).merge(cfg)
      object!(cfg['paths'], DESTINATIONS)
      object!(cfg['video_formats'], VIDEO_TYPES)
      raise Problem, 'Settings exceed the allowed size' if JSON.generate(cfg).bytesize > Settings::MAX_BYTES
      checked = settings.validate(Settings.migrate_3d(cfg))
      checked['paths'].each_value do |path|
        unknown = path.scan(/\{([A-Z]+)\}/).flatten - %w[LABEL TYPE DRIVE DATE TIME YEAR]
        raise Problem, 'Unknown destination placeholder' unless unknown.empty?
      end
      if doc.key?('history')
        records!(doc['history'], 'history') do |job|
          object!(job, JOB_FIELDS, %w[path bytes size size_warning suggestions audio_warning stereo_warning video_errors video_incomplete video_report audio_report display_title log_id drive_rip])
          raise Problem unless [true, false].include?(job.fetch('drive_rip', false))
          if job.key?('log_id')
            id = job['log_id']
            raise Problem unless id.is_a?(String) && JobLog::ID.match?(id) && id.partition('-').first == job['drive']
          end
          raise Problem if job.key?('display_title') && !job['display_title'].is_a?(String)
          raise Problem unless [true, false].include?(job.fetch('audio_warning', false))
          raise Problem unless [true, false].include?(job.fetch('stereo_warning', false))
          %w[video_errors video_incomplete].each do |flag|
            raise Problem unless [true, false].include?(job.fetch(flag, false))
          end
          raise Problem if job.key?('video_report') && !job['video_report'].is_a?(String)
          audio_report!(job['audio_report']) if job.key?('audio_report')
          titles = job.fetch('suggestions', [])
          raise Problem unless titles.is_a?(Array) && titles.size <= 7 && titles.all? { |s| s.is_a?(String) && s.size <= 255 }
          timestamp!(job['time'])
          raise Problem unless drive?(job['drive']) && TYPES.include?(job['kind']) && JOB_STATES.include?(job['state'])
          raise Problem unless %w[message label].all? { |key| job[key].is_a?(String) }
          raise Problem unless job['path'].nil? || job['path'].is_a?(String)
          raise Problem unless [true, false].include?(job.fetch('size_warning', false))
          raise Problem unless %w[size bytes].all? { |k| job[k].nil? || (job[k].is_a?(Integer) && job[k] >= 0) }
          duration = job['duration']
          raise Problem unless duration.is_a?(Numeric) && duration.finite? && duration >= 0
        end
      end
      validate_logs(doc['logs']) if doc.key?('logs')
      doc.slice('history', 'logs').merge('settings' => checked)
    end

    def audio_report!(report)
      object!(report, %w[summary sections logs])
      raise Problem unless report['summary'].is_a?(String)
      records!(report['sections'], 'report') do |section|
        object!(section, %w[title rows])
        raise Problem unless section['title'].is_a?(String)
        records!(section['rows'], 'detail') do |pair|
          raise Problem unless pair.is_a?(Array) && pair.size == 2 && pair.all? { |s| s.is_a?(String) }
        end
      end
      logs = report['logs']
      raise Problem unless logs.is_a?(Array) && logs.size <= 7 && logs.all? { |log| log.is_a?(String) }
    end

    def validate_logs(logs)
      object!(logs, %w[events files])
      records!(logs['events'], 'log') do |event|
        object!(event, %w[time drive message level])
        timestamp!(event['time'])
        raise Problem unless event['drive'].nil? || drive?(event['drive'])
        raise Problem unless LEVELS.include?(event['level']) && event['message'].is_a?(String)
      end
      raise Problem unless logs['files'].is_a?(Hash)
      object!(logs['files'], [], RuntimeLog::NAMES + logs['files'].keys.grep(JobLog::FILE))
      logs['files'].each_value do |file|
        object!(file, %w[text modified_at])
        timestamp!(file['modified_at'])
        raise Problem, 'Invalid log file contents' unless file['text'].is_a?(String) && !file['text'].include?("\0")
      end
    end

    def object!(obj, required, optional = [])
      unless obj.is_a?(Hash) && (required - obj.keys).empty? && (obj.keys - required - optional).empty?
        raise Problem, 'Incomplete backup or unknown fields'
      end
    end

    def records!(list, section)
      raise Problem, "Invalid #{section} list" unless list.is_a?(Array)
      list.each_with_index do |record, i|
        yield record
      rescue Problem
        raise Problem, "Invalid #{section} entry #{i + 1}"
      end
    end

    def timestamp!(value)
      unless value.is_a?(String) && value.match?(/\A\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,9})?(?:Z|[+-]\d\d:\d\d)\z/) &&
             Time.iso8601(value).strftime('%FT%T') == value[0, 19]
        raise Problem, 'Invalid backup timestamp'
      end
    rescue ArgumentError
      raise Problem, 'Invalid backup timestamp'
    end

    def drive?(value)
      value.is_a?(String) && value.match?(/\A#{JobLog::SOURCE}\z/)
    end
  end

  # The station serializes these operations with drive scheduling and writes
  # to the journal. Confirmation references exactly one validated preview.
  class Backup
    def initialize(home, settings, journal)
      @settings, @journal = settings, journal
      @files = RecordFiles.new(journal)
      @safety = File.join(home, 'backups', 'before-import.json')
    end

    def export(history:, logs:)
      BackupFormat.encode(current(history: history, logs: logs))
    end

    def preview(doc, local:)
      data = BackupFormat.validate(doc, @settings)
      before = current(history: data.key?('history'), logs: data.key?('logs'))
      kept = []
      unless local
        Settings::LOCAL_ONLY.each do |key|
          kept << key if data['settings'][key] != before['settings'][key]
          data['settings'][key] = before['settings'][key]
        end
      end
      token = SecureRandom.hex(24)
      @pending = { token: token, expires: clock + 600, local: local, data: data, original: fingerprint(before) }
      { token: token, before: summary(before), after: summary(data), kept: kept,
        version: doc['version'], exported_at: doc['exported_at'] }
    end

    def restore(token, local:)
      pending = @pending
      unless pending && pending[:token] == token && pending[:local] == local && clock < pending[:expires]
        raise Problem, 'Preview this backup again before importing'
      end
      @pending = nil
      data = pending.fetch(:data)
      before = current(history: data.key?('history'), logs: data.key?('logs'))
      unless fingerprint(before) == pending[:original]
        raise Problem, 'Station data changed. Review a new preview before importing.'
      end

      FileUtils.mkdir_p(File.dirname(@safety))
      backup = FileBatch.new
      backup.put(@safety, BackupFormat.encode(before))
      backup.commit {}

      batch = FileBatch.new
      batch.put(@settings.path, JSON.pretty_generate(data.fetch('settings')))
      @files.replace(batch, data)
      reload = lambda do
        @settings.reload
        @journal.reload
        yield
      end
      begin
        batch.commit(&reload)
      rescue StandardError
        reload.call
        raise
      end
      @settings.current
    end

    def delete(section, scope)
      batch = FileBatch.new
      @files.purge(batch, section, scope)
      batch.commit { @journal.reload }
    rescue SystemCallError
      @journal.reload
      raise
    end

    private

    def current(history:, logs:)
      @files.snapshot(history: history, logs: logs).merge('settings' => @settings.current)
    end

    def fingerprint(data)
      Digest::SHA256.hexdigest(JSON.generate(data))
    end

    def summary(data)
      result = { settings: data.fetch('settings') }
      result[:history] = data['history'].length if data.key?('history')
      if data.key?('logs')
        result[:logs] = data['logs']['events'].length
        result[:files] = data['logs']['files'].keys.sort
      end
      result
    end

    def clock
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
