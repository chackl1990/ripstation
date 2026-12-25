# frozen_string_literal: true

require_relative 'job_log'

module RipStation
  # Match only directories created by Task#create_work_directory. A .partial
  # suffix alone is not evidence that a name belongs to RipStation.
  class WorkFolders
    NAME = /\A(?:Audio-[A-Z]|Video-#{JobLog::SOURCE.source})-[0-9a-f]{12}\.partial\z/i
    TOKENS = {
      '{LABEL}' => '.{1,100}', '{DRIVE}' => JobLog::SOURCE.source, '{YEAR}' => '\d{4}',
      '{DATE}' => '\d{4}-\d\d-\d\d', '{TIME}' => '\d\d-\d\d-\d\d'
    }.freeze

    def initialize(journal, &stopping)
      @journal = journal
      @stopping = stopping
      @visited = {}
      @removed = 0
    end

    def clean(paths)
      targets = paths.map do |kind, template|
        template.tr('\\', '/').gsub('{TYPE}', kind.delete_suffix('_mkv'))
      end
      targets.uniq.each do |path|
        break if @stopping.call
        root = path[%r{\A(?:[A-Za-z]:/|//[^/]+/[^/]+|/)}]
        next unless root && !root.include?('{')
        walk(root, path.delete_prefix(root).split('/').reject(&:empty?))
      end
      @journal.log("Startup cleanup removed #{@removed} empty work folders") if @removed.positive?
    end

    private

    # Follow the template one component at a time, never an unrestricted
    # recursive search. Literal brackets and other glob characters stay literal.
    def walk(dir, parts)
      return if @stopping.call
      if parts.empty?
        return if @visited[dir]
        @visited[dir] = true
        Dir.each_child(dir) do |name|
          break if @stopping.call
          remove_empty(File.join(dir, name)) if NAME.match?(name)
        end
        return
      end

      part, *rest = parts
      unless part.include?('{')
        path = File.join(dir, part)
        walk(path, rest) if directory?(path)
        return
      end
      pattern = part.split(/(\{[A-Z]+\})/).map { |s| TOKENS.fetch(s) { Regexp.escape(s) } }.join
      match = /\A#{pattern}\z/i
      Dir.each_child(dir) do |name|
        break if @stopping.call
        next if name.downcase.end_with?('.partial') || !match.match?(name)
        path = File.join(dir, name)
        walk(path, rest) if directory?(path)
      end
    rescue Errno::ENOENT, Errno::ENOTDIR
      # Destinations need not exist before the first copy.
    rescue SystemCallError, Problem => e
      @journal.log("Startup cleanup skipped #{dir}: #{e.message}", nil, 'warning')
    end

    def directory?(path)
      return Windows.plain_directory?(path) if Gem.win_platform?
      File.lstat(path).directory?
    rescue Errno::ENOENT, Errno::ENOTDIR
      false
    end

    def remove_empty(path)
      return unless directory?(path) && Dir.empty?(path)
      Dir.rmdir(path)
      @removed += 1
    rescue Errno::ENOENT, Errno::ENOTEMPTY, Errno::EEXIST
      # The directory disappeared or received a file while we were checking.
    rescue SystemCallError, Problem => e
      @journal.log("Startup cleanup skipped #{path}: #{e.message}", nil, 'warning')
    end
  end
end
