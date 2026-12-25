# frozen_string_literal: true

require_relative 'disc_folders'
require_relative 'output'

module RipStation
  # The station mutex serializes reservations and edits with drive state.
  # Only job-specific settings are frozen. Automation stays live during a rip.
  class IsoQueue
    MAX_JOBS = 1000
    DELAY = 5
    ACTIVE = %w[mounting queued running ejecting].freeze
    FINISHED = %w[completed failed cancelled skipped].freeze
    PROFILE = (BD3D::OPTIONS.keys + Video2D::OPTIONS.keys +
               %w[sbs bd3d_codec bd3d_quality bd3d_crf bd3d_test bd3d_test_minutes min_minutes]).freeze
    SAVED = PROFILE + %w[paths video_formats]
    attr_reader :jobs, :running

    def initialize(home, settings, journal)
      @file = File.join(home, 'data', 'iso-jobs.json')
      @settings = settings
      @jobs = []
      @running = false
      @next_mount = 0
      return unless File.file?(@file)

      doc = JSON.parse(File.binread(@file), allow_duplicate_key: false)
      @running = doc.fetch('running') == true
      @next_mount = [doc.fetch('next_mount', 0).to_f, Time.now.to_f + DELAY].min
      rows = doc.fetch('jobs')
      raise Problem, 'Invalid job list' unless rows.is_a?(Array) && rows.size <= MAX_JOBS
      @jobs = rows.map do |entry|
        row = entry.transform_keys(&:to_sym)
        raise Problem, 'Invalid job' unless row.fetch(:id).match?(/\A[0-9a-f]{24}\z/)
        raise Problem, 'Invalid job state' unless (ACTIVE + FINISHED + ['waiting']).include?(row.fetch(:state))
        if row[:source_drive]
          raise Problem, 'Invalid job source' if row[:folder_kind]
          unless row[:series] == true && /\A[A-Z]\z/.match?(row[:source_drive]) &&
                 /\A[0-9a-f]{64}\z/.match?(row[:disc_key]) && row[:source].is_a?(String)
            raise Problem, 'Invalid quality test drive'
          end
        elsif row[:folder_kind]
          row[:source] = IsoImages.path(row.fetch(:source), folder: true)
          unless DiscFolders::KINDS.include?(row[:folder_kind]) && !row[:source].empty?
            raise Problem, 'Invalid disc folder'
          end
        else
          row[:source] = IsoImages.path(row.fetch(:source))
        end
        row[:settings] = settings.validate(Settings.migrate_3d(row.fetch(:settings))).slice(*SAVED)
        row[:options] = validate(row.fetch(:options), row[:settings])
        check_series(row[:options]) if row[:series]
        check_source(row, row[:options])
        if ACTIVE.include?(row[:state])
          # A shutdown may have happened between history and queue writes.
          completed = journal.jobs.find { |job| row[:job_id] && job[:job_id] == row[:job_id] && job[:state] == 'completed' }
          if completed
            row.merge!(completed.slice(:state, :message, :path, :stereo_warning, :video_errors, :video_incomplete))
          else
            row.merge!(state: 'waiting', message: 'Interrupted. Will restart from the beginning.')
          end
          row.delete(:letter)
          row[:state] = 'cancelled' if row.delete(:cancel) && !completed
          row.delete(:error)
        end
        row
      end
      raise Problem, 'Duplicate job IDs' unless @jobs.uniq { |job| job[:id] }.size == @jobs.size
      save
    rescue JSON::ParserError, KeyError, TypeError, NoMethodError, SystemCallError, Problem => e
      # Keep the original file available for recovery, and allow physical drives to run.
      @jobs, @running = [], false
      @error = 'Cannot load data/iso-jobs.json. Check the file and restart RipStation.'
      journal.log("#{@error} #{e.message}", nil, 'error')
    end

    def validate(options, saved)
      fields = PROFILE + %w[mode destination name]
      unless options.is_a?(Hash) && (options.keys - fields).empty?
        raise Problem, 'Invalid job settings'
      end
      cfg = saved.slice(*PROFILE).merge('mode' => 'auto', 'name' => '', 'destination' => '').merge(options)
      raise Problem, 'Choose an output format' unless (%w[auto iso mkv sbs] + Video2D::MODES).include?(cfg['mode'])
      cfg['bd3d_test'] = false unless %w[auto sbs].include?(cfg['mode'])
      cfg['video2d_test'] = false unless %w[auto ffmpeg_encode].include?(cfg['mode'])
      formats = saved.fetch('video_formats').dup
      formats['bluray_3d'] = 'mkv' if cfg['mode'] == 'sbs'
      @settings.validate(cfg.slice(*PROFILE).merge('video_formats' => formats))
      unless cfg['destination'] == ''
        cfg['destination'] = Targets.destination(cfg['destination'])
        raise Problem, 'Destination too long' if cfg['destination'].size > 4096
      end
      cfg['name'] = cfg['name'].strip if cfg['name'].is_a?(String)
      Output.filename(cfg['name'], '') unless cfg['name'] == ''
      cfg
    end

    def check_source(row, options)
      kind = row[:folder_kind] || row[:source_kind]
      return unless kind
      check_direct(kind, options['mode'])
      raise Problem, 'Disc folders require MKV output' if row[:folder_kind] && options['mode'] == 'iso'
      if options['mode'] == 'sbs' && kind != 'bluray_3d'
        raise Problem, 'Side-by-side output requires a 3D Blu-ray'
      end
    end

    def check_direct(kind, mode)
      if mode == 'mkvmerge' && !Video2D::DIRECT_TYPES.include?(kind)
        raise Problem, 'MKVToolNix Direct requires a Blu-ray source'
      end
    end

    def config(row, kind)
      opts = row[:options]
      saved = row[:settings]
      formats = saved['video_formats'].dup
      check_source(row, opts)
      check_direct(kind, opts['mode'])
      if row[:folder_kind] && formats[kind] == 'iso'
        formats[kind] = kind == 'bluray_3d' ? 'mkv_2d' : 'mkv'
      end
      if opts['mode'] == 'sbs' && kind != 'bluray_3d'
        raise Problem, 'Side-by-side output requires a 3D Blu-ray'
      end
      if Video2D::MODES.include?(opts['mode']) && !Video2D::TYPES.include?(kind)
        raise Problem, 'FFmpeg 2D requires a DVD or Blu-ray video source'
      end
      if opts['mode'] == 'mkv' && !VIDEO_TYPES.include?(kind)
        raise Problem, 'MKV output requires a video disc'
      end
      if VIDEO_TYPES.include?(kind)
        formats[kind] = case opts['mode']
                        when 'sbs' then 'mkv'
                        when *Video2D::MODES then opts['mode']
                        when 'mkv' then kind == 'bluray_3d' ? 'mkv_2d' : 'mkv'
                        when 'iso' then 'iso'
                        else formats[kind]
                        end
      end
      paths = saved['paths'].dup
      paths.transform_values! { opts['destination'] } unless opts['destination'].empty?
      cfg = @settings.current.merge(opts.slice(*PROFILE)).merge('video_formats' => formats, 'paths' => paths)
      cfg['quality_series'] = true if row[:series]
      cfg
    end

    def check_series(options)
      return if options['mode'] == 'sbs' && options['bd3d_test']
      return if options['mode'] == 'ffmpeg_encode' && options['video2d_test']
      raise Problem, 'Quality tests require compressed 2D or 3D test clips'
    end

    def drive_letters
      @jobs.filter_map { |job| job[:source_drive] unless FINISHED.include?(job[:state]) }.uniq
    end

    def drive_job(letter)
      @jobs.find { |job| job[:source_drive] == letter && !FINISHED.include?(job[:state]) }
    end

    def add_series(data, source)
      levels = data['levels']
      unless levels.is_a?(Array) && levels.size.between?(2, 51) && levels.uniq == levels &&
             levels.all? { |n| n.is_a?(Integer) && n.between?(1, 51) }
        raise Problem, 'Enter at least two different whole quality values from 1 to 51'
      end
      raise Problem, "The list can contain up to #{MAX_JOBS} jobs." if @jobs.size + levels.size > MAX_JOBS
      saved = @settings.current.slice(*SAVED)
      options = validate(data['options'], saved)
      check_series(options)
      check_source(source, options)
      prefix = options['mode'] == 'sbs' ? 'bd3d' : 'video2d'
      field = BD3D::ENCODERS.fetch(options["#{prefix}_encoder"])[:field].sub('bd3d', prefix)
      # Commit the whole series together, in the order entered by the operator.
      @jobs.concat(levels.map do |level|
        opts = options.merge("#{prefix}_quality" => 'custom', field => level)
        source.merge(id: SecureRandom.hex(12), state: 'waiting', settings: saved, options: opts, series: true)
      end)
    end

    def find(id)
      @jobs.find { |job| job[:id] == id } || raise(Problem, 'Job no longer available')
    end

    def title_suffix(job)
      mode = job[:options]['mode']
      return '.iso' if mode == 'iso'
      kind = job[:folder_kind]
      kind ||= 'bluray_3d' if mode == 'sbs'
      kind ||= 'bluray_video' if Video2D::MODES.include?(mode)
      # For an unmounted ISO in automatic mode only the base name is known.
      kind ? Output.suffix(config(job, kind), kind: kind) : ''
    end

    def save_title(job, title)
      previous = job[:options]
      # Jobs added together can share the same initial settings.
      job[:options] = previous.merge('name' => title)
      save
      job.delete(:movie_search)
    rescue SystemCallError
      job[:options] = previous
      raise
    end

    # All NAS access happens before the station takes the scheduling lock.
    def sources(data, demo: false)
      return unless data['action'] == 'add' || (data['action'] == 'series' && !data.key?('drive'))
      paths = data['action'] == 'add' ? data['paths'] : [data['path']]
      unless paths.is_a?(Array) && paths.size.between?(1, MAX_JOBS)
        raise Problem, "Select between 1 and #{MAX_JOBS} sources"
      end
      paths.map { |path| DiscFolders.source(path, demo: demo) }
    end

    def edit(data, drive = nil, prepared = nil)
      raise Problem, @error if @error
      action = data['action']
      expected = { 'start' => [], 'pause' => [], 'add' => %w[options paths], 'edit' => %w[id options],
                   'series' => drive ? %w[disc_key drive levels options] : %w[levels options path],
                   'remove' => ['id'], 'retry' => ['id'], 'move' => %w[direction id] }[action]
      raise Problem, 'Invalid job action' unless expected && data.keys.sort == ['action', *expected]
      row = find(data['id']) if data.key?('id')
      raise Problem, 'Cancel the active job first' if row && ACTIVE.include?(row[:state])
      before = [@running, @jobs.dup, row&.dup]
      case action
      when 'series'
        add_series(data, drive || (prepared || sources(data)).first)
      when 'add'
        inputs = prepared || sources(data)
        raise Problem, "The list can contain up to #{MAX_JOBS} jobs." if inputs.size + @jobs.size > MAX_JOBS
        saved = @settings.current.slice(*SAVED)
        opts = validate(data['options'], saved)
        @jobs.concat(inputs.map do |input|
          check_source(input, opts)
          input.merge(id: SecureRandom.hex(12), state: 'waiting', settings: saved, options: opts)
        end)
      when 'start'
        raise Problem, 'Add or retry a job first' unless @jobs.any? { |j| !FINISHED.include?(j[:state]) }
        @running = true
      when 'pause'
        @running = false
      when 'remove'
        @jobs.delete(row)
      when 'edit'
        raise Problem, 'Retry the job to edit its settings' unless row[:state] == 'waiting'
        options = validate(data['options'], row[:settings])
        check_series(options) if row[:series]
        check_source(row, options)
        row[:options] = options
        row.delete(:movie_search)
      when 'retry'
        raise Problem, 'Job already queued' unless FINISHED.include?(row[:state])
        row.replace(row.slice(:id, :source, :folder_kind, :source_drive, :source_kind, :disc_key, :settings, :options, :series).merge(state: 'waiting'))
      when 'move'
        pending = @jobs.select { |j| j[:state] == 'waiting' }
        index = pending.index(row)
        delta = data['direction']
        unless index && [-1, 1].any? { |n| n.eql?(delta) } && (index + delta).between?(0, pending.size - 1)
          raise Problem, 'Cannot move this job'
        end
        a, b = @jobs.index(row), @jobs.index(pending[index + delta])
        @jobs[a], @jobs[b] = @jobs[b], @jobs[a]
      end
      save
    rescue SystemCallError
      if before
        @running, @jobs, previous = before
        row.replace(previous) if row
      end
      raise
    end

    def delay
      [(@next_mount - Time.now.to_f).ceil, 0].max
    end

    def finish(row, result)
      row.merge!(result.slice(:state, :message, :path, :display_title, :stereo_warning, :video_errors, :video_incomplete))
      unless row[:state] == 'waiting'
        row.delete(:movie_search)
        row.delete(:imdb_matches)
      end
      row.delete(:letter)
      @next_mount = Time.now.to_f + DELAY
      save
    end

    def snapshot(drives)
      rows = @jobs.map do |job|
        drive = drives[job[:letter]]
        info = job.except(:settings, :disc_key, :movie_search)
        if drive && job[:id] == drive[:batch_id]
          info.merge!(drive.slice(:kind, :percent, :phase, :display_title, :output_name, :eta, :eta_step, :message, :path,
                                  :suffix, :suggestions, :imdb_matches))
        end
        info.merge(default_3d: job[:settings]['video_formats']['bluray_3d'], formats: job[:settings]['video_formats'])
      end
      { running: @running, jobs: rows, delay: delay, error: @error }
    end

    def pause
      @running = false
    end

    def save
      @running = false if @jobs.all? { |job| FINISHED.include?(job[:state]) }
      # Persist the selected title, never transient requests, posters or search results.
      rows = @jobs.map { |job| job.except(:movie_search, :imdb_matches) }
      data = JSON.generate(running: @running, next_mount: @next_mount, jobs: rows)
      File.open(@file + '.new', 'wb') do |out|
        out.write(data)
        out.fsync
      end
      File.rename(@file + '.new', @file)
    end
  end
end
