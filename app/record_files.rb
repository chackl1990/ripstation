# frozen_string_literal: true

require_relative 'store'
require_relative 'output'

module RipStation
  # Stage replacements alongside their originals. Keep the originals until
  # all renames and the in-memory reload have succeeded.
  class FileBatch
    def initialize
      @changes = {}
    end

    def put(path, content, modified: nil)
      @changes[path] = [content, modified]
    end

    def commit
      id = SecureRandom.hex(10)
      staged = {}
      saved = {}
      @changes.each do |path, (content, modified)|
        raise Problem, "Unexpected file at #{path}" if File.symlink?(path) || (File.exist?(path) && !File.file?(path))
        next if content.nil?
        temp = "#{path}.#{id}.new"
        File.open(temp, 'wbx') do |out|
          staged[path] = temp
          out.write(content)
          out.fsync
        end
        File.utime(modified, modified, temp) if modified
      end
      @changes.each_key do |path|
        old = File.exist?(path) ? "#{path}.#{id}.old" : nil
        File.rename(path, old) if old
        saved[path] = old
        File.rename(staged[path], path) if staged.key?(path)
      end
      yield
    rescue StandardError
      saved.to_a.reverse_each do |path, old|
        File.delete(path) if File.exist?(path)
        File.rename(old, path) if old
      end
      raise
    else
      saved.each_value { |old| FileUtils.rm_f(old) if old }
    ensure
      staged.each_value { |temp| FileUtils.rm_f(temp) }
    end
  end

  # Read the complete files, independently of the 500-row dashboard cache.
  # All paths are derived locally, never supplied by an uploaded file.
  class RecordFiles
    LOCAL_KEYS = %w[job_id suffix].freeze

    def initialize(journal)
      @journal = journal
    end

    def snapshot(history:, logs:)
      data = {}
      data['history'] = rows(@journal.history).map { |job| job.except(*LOCAL_KEYS) } if history
      if logs
        files = {}
        auxiliary do |name, path|
          next unless regular?(path)
          files[name] = { 'modified_at' => File.mtime(path).iso8601(6), 'text' => log_text(path) }
        end
        data['logs'] = { 'events' => @journal.daily_files.flat_map { |path| rows(path) }, 'files' => files }
      end
      data
    end

    def replace(batch, data)
      if data.key?('history')
        # An uploaded history path must never grant permission to move
        # anything. Keep local IDs only on unchanged, known jobs.
        known = {}
        rows(@journal.history).each { |job| known[job.except(*LOCAL_KEYS)] = job if job['job_id'] }
        history = data['history'].map { |job| known.delete(job) || job }
        batch.put(@journal.history, json_lines(history))
      end
      return unless data.key?('logs')
      logs = data.fetch('logs')
      @journal.daily_files.each { |path| batch.put(path, nil) }
      logs.fetch('events').group_by { |row| row.fetch('time')[0, 10] }.each do |day, events|
        batch.put(File.join(@journal.folder, "#{day}.jsonl"), json_lines(events))
      end
      auxiliary(logs.fetch('files').keys) do |name, path|
        item = logs.fetch('files')[name]
        batch.put(path, item&.fetch('text'), modified: item && Time.iso8601(item.fetch('modified_at')))
      end
    end

    def rename(job, name, demo:)
      history = rows(@journal.history)
      source = job.fetch(:path)
      entry = history.reverse_each.find do |row|
        row['job_id'] && row['path'].tr('\\', '/').casecmp?(source.tr('\\', '/'))
      end
      raise Problem, 'The output has changed since this job' unless entry && entry['job_id'] == job[:job_id]
      target = Output.rename_existing(source, name, job.fetch(:suffix), job[:bytes], demo: demo)
      begin
        entry['path'] = target
        entry['display_title'] = target.split(%r{[/\\]}).last
        batch = FileBatch.new
        batch.put(@journal.history, json_lines(history))
        batch.commit { @journal.reload }
      rescue StandardError
        Output.move(target, source) unless demo || target == source
        @journal.reload
        raise
      end
      target
    end

    def purge(batch, section, scope, now: Time.now)
      raise Problem, 'Choose logs or history' unless %w[logs history].include?(section)
      raise Problem, 'Choose a deletion period' unless %w[older_24h all].include?(scope)
      cutoff = now - 86_400 if scope == 'older_24h'
      paths = section == 'logs' ? @journal.daily_files + @journal.login_files : [@journal.history]
      paths.each do |path|
        next unless regular?(path)
        retained = cutoff && File.foreach(path, encoding: 'UTF-8').reject do |line|
          Time.iso8601(JSON.parse(line).fetch('time')) < cutoff
        rescue JSON::ParserError, ArgumentError, KeyError, TypeError, NoMethodError
          false # Keep a damaged record if its age is unknown.
        end.join
        batch.put(path, retained) unless retained && retained.bytesize == File.size(path)
      end
      return unless section == 'logs'
      auxiliary do |_name, path|
        next unless regular?(path)
        unless cutoff
          batch.put(path, nil)
          next
        end
        text = log_text(path)
        stamp = File.mtime(path)
        retained = text.each_line.reject do |line|
          # Legacy console output may have no timestamp. Continuation lines
          # belong to the preceding record, otherwise use the file's mtime.
          stamp = timestamp(line) || stamp
          stamp < cutoff
        end.join
        batch.put(path, retained.empty? ? nil : retained) if retained != text || (text.empty? && stamp < cutoff)
      end
    end

    private

    def auxiliary(extra = [])
      names = RuntimeLog::NAMES | JobLog.names(@journal.folder) | extra.grep(JobLog::FILE)
      names.each { |name| yield name, File.join(@journal.folder, name) }
    end

    def regular?(path)
      raise Problem, "Unexpected link at #{path}" if File.symlink?(path)
      File.file?(path)
    end

    def log_text(path)
      bytes = File.binread(path)
      if bytes.start_with?("\xff\xfe".b, "\xfe\xff".b)
        bytes.encode('UTF-8', 'UTF-16')
      else
        bytes.force_encoding('UTF-8').scrub
      end
    end

    def timestamp(line)
      if (iso = line[/\A\uFEFF?(\d{4}-\d\d-\d\dT\S+)/, 1])
        Time.iso8601(iso)
      elsif (local = line[/\A\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)\]/, 1])
        Time.strptime(local, '%F %T')
      end
    rescue ArgumentError
      nil
    end

    def rows(path)
      return [] unless regular?(path)
      File.foreach(path, encoding: 'UTF-8').filter_map do |line|
        JSON.parse(line) unless line.strip.empty?
      rescue JSON::ParserError
        raise Problem, "Cannot back up an invalid record in #{File.basename(path)}"
      end
    end

    def json_lines(rows)
      rows.each_with_object(+'') { |row, text| text << JSON.generate(row) << "\n" }
    end
  end
end
