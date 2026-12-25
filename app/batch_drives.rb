# frozen_string_literal: true

require_relative 'iso_queue'

module RipStation
  module BatchDrives
    def jobs
      @lock.synchronize do
        snapshot = @batch.snapshot(live_drives)
        reports = @journal.jobs.filter_map { |job| job[:video_report_id] }.to_set
        snapshot[:jobs].each do |row|
          row[:video_report_id] = row[:job_id] if reports.include?(row[:job_id])
        end
        snapshot.merge(paused: @paused, blocked: !!(@drain || @updating),
                                       drive_rips: @journal.drive_rips,
                                       encode: pool_usage('max_encode_jobs'), copy: pool_usage('max_copy_jobs'),
                                       defaults: @settings.current.slice(*IsoQueue::PROFILE, 'video_formats'),
                                       presets: BD3D::ENCODERS['cpu'][:levels], encoders: BD3D::ENCODERS)
      end
    end

    def quality_drives
      quality_letters.map { |letter| quality_drive(letter) }
    end

    def change_jobs(data)
      # Slow drives and shares must not hold up the dashboard.
      sources = @batch.sources(data, demo: @demo)
      drive = quality_source(data) if data['action'] == 'series' && data.key?('drive')
      @lock.synchronize do
        raise Problem, 'Station is stopping' if @closing || @maintenance
        if data['action'] == 'cancel'
          raise Problem, 'Confirm cancellation first' unless data.keys.sort == %w[action confirm id] && data['confirm'] == true
          job = @batch.find(data['id'])
          raise Problem, 'Job is no longer active' unless %w[mounting queued running].include?(job[:state])
          job[:cancel] = true
          @requests[job[:letter]] = 'cancel' if job[:state] == 'running'
        else
          row = @batch.find(data['id']) if %w[retry remove].include?(data['action'])
          letter = drive&.fetch(:source_drive) || row&.dig(:source_drive)
          removing = data['action'] == 'remove'
          raise Problem, 'Drive is busy' if letter && !removing && quality_busy?(letter)
          @batch.edit(data, drive, sources)
          if letter
            reconcile
            # Remember the reservation even if the monitor hasn't polled yet.
            if removing && row[:state] == 'waiting' && @states[letter] && !@batch.drive_job(letter)
              @states[letter][:removed_test] = row[:disc_key]
            end
          end
        end
        start_batch_worker if @batch.running
      end
      { ok: true }
    end

    def scan_isos(raw, recursive)
      path = IsoImages.path(raw, folder: true)
      raise Problem, 'Choose a folder' if path.empty? || ![true, false].include?(recursive)
      @device.scan_isos(path, recursive, IsoQueue::MAX_JOBS)
    end

    private

    def quality_letters
      # Windows enumerates all optical letters, including virtual drives.
      # Avoid opening every device a second time to classify Windows mounts.
      letters = @device.available
      letters |= @device.mounted_drives if @demo
      letters.sort
    end

    def quality_busy?(letter)
      @images[letter]&.dig(:batch_id) || @images[letter]&.dig(:eject_failed) ||
        @image_action == letter || @image_action == :mount || @requests[letter] == 'eject' ||
        (@states.key?(letter) && busy?(letter))
    end

    def quality_key(disc)
      return unless disc && Video2D::TYPES.include?(disc[:kind]) && disc[:id] && !disc[:uncertain]
      Digest::SHA256.hexdigest(JSON.generate(disc[:id]))
    end

    def quality_drive(letter)
      return { letter: letter, reason: 'In use' } if @lock.synchronize { quality_busy?(letter) }
      model, disc = @device.probe(letter)
      key = quality_key(disc)
      reason = (disc ? 'No readable DVD or Blu-ray' : 'No disc') unless key
      { letter: letter, model: model, label: disc&.dig(:label), kind: disc&.dig(:kind), disc_key: key, reason: reason }
    rescue StandardError
      { letter: letter, reason: 'Drive not ready' }
    end

    def quality_source(data)
      letter = data['drive']
      raise Problem, 'Choose an optical drive' unless quality_letters.include?(letter)
      drive = quality_drive(letter)
      raise Problem, drive[:reason] if drive[:reason]
      raise Problem, 'Disc changed. Select the drive again.' unless drive[:disc_key] == data['disc_key']
      { source_drive: letter, disc_key: drive[:disc_key], source: drive[:label], source_kind: drive[:kind] }
    end

    def fail_drive_tests(job, message)
      letter = job[:source_drive]
      @batch.jobs.each do |row|
        next unless row[:source_drive] == letter && row[:disc_key] == job[:disc_key]
        next unless row[:state] == 'waiting' || row.equal?(job)
        row.delete(:letter)
        row.delete(:movie_search)
        row.delete(:imdb_matches)
        row.merge!(state: 'failed', message: message)
      end
      @journal.log(message, letter, 'error')
      @batch.save
      reconcile
    end

    def start_batch_worker
      return if @batch_thread&.alive?
      @batch_thread = Thread.new do
        loop do
          break if @closing
          begin
            batch_step
          rescue StandardError => e
            @lock.synchronize { @batch.pause }
            @journal.log("Job queue paused · #{e.message}", nil, 'error')
          end
          sleep 0.25
        end
      end
    end

    def pool_usage(pool)
      count = @states.values.count { |d| d[:pool] == pool && busy?(d[:letter]) }
      { active: count, limit: @settings.current.fetch(pool) }
    end

    def pool_available?(pool)
      usage = pool_usage(pool)
      usage[:active] < usage[:limit]
    end

    # A queued image may already be mounted when a paused station exits.
    # Its persisted job will return to waiting on startup. Don't leave
    # Windows holding the old file while the station is stopped.
    def release_pending_mounts
      @images.each do |letter, image|
        next unless image[:batch_id] && image[:created] && !image[:replaced]
        eject_completed_image(letter, image)
      end
    end

    def batch_step
      work = @lock.synchronize do
        return if @closing || @maintenance || @cleanup || @image_action
        # A queued drive can be cancelled even while the list is paused.
        failed = @batch.jobs.find { |job| job[:state] == 'queued' && (job[:cancel] || job[:error]) }
        if failed
          failed[:state] = 'ejecting'
          [failed, @images.fetch(failed[:letter])]
        else
          return unless @batch.running && !@paused && !@drain && !@updating && @batch.delay.zero?
          job = next_batch_job
          # A drive's own monitor claims its tests without mounting an image.
          return if !job || job[:source_drive]
          if job[:folder_kind]
            start_folder_job(job)
            return
          end
          job[:state] = 'mounting'
          @batch.save
          [job, nil]
        end
      end
      job, image = work
      if image
        release_queued_image(job, image)
      else
        mount_batch_job(job)
      end
    end

    def next_batch_job
      # Don't consume a Windows letter for every file on a share. Discover
      # one unknown medium at a time, then share the ordinary drive limits.
      pending = @batch.jobs.select { |j| j[:state] == 'queued' }
      return if pending.any? { |job| !@states[job[:letter]]&.dig(:kind) }
      occupied = @images.values.map { |image| image[:path].downcase }
      occupied.concat(@states.values.filter_map { |row| row[:folder]&.downcase })
      waiting_pools = pending.map { |job| @states[job[:letter]][:pool] }
      available = %w[max_encode_jobs max_copy_jobs].select do |pool|
        !waiting_pools.include?(pool) && pool_available?(pool)
      end
      return if available.empty?
      @batch.jobs.find do |job|
        next false unless job[:state] == 'waiting'
        if job[:source_drive]
          next false if quality_busy?(job[:source_drive])
        else
          next false if occupied.include?(job[:source].downcase)
        end
        if (kind = job[:folder_kind] || job[:source_kind])
          disc = { kind: kind }
          cfg = @batch.config(job, disc[:kind])
          pool = Targets.pool(cfg, disc)
          next available.include?(pool) && !@tool_repair&.waiting_for(disc, cfg)
        end
        case job[:options]['mode']
        when 'sbs', 'ffmpeg_encode'
          available.include?('max_encode_jobs')
        when 'auto'
          # An ISO's actual type is only known after mounting. Limit discovery
          # to one pending image and check the actual pool again on the drive.
          pending.empty? && (available.include?('max_copy_jobs') ||
            VIDEO_TYPES.any? { |type| Targets.pool(job[:settings], kind: type) == 'max_encode_jobs' })
        else
          available.include?('max_copy_jobs')
        end
      end
    end

    # A folder occupies a job slot, never a Windows drive letter. The
    # short-lived worker is joined on shutdown just like a drive monitor.
    def start_folder_job(job)
      slot = (1..).find { |n| !@states.key?("Folder#{n}") }
      letter = "Folder#{slot}"
      root = job.fetch(:source)
      kind = job.fetch(:folder_kind)
      cfg = @batch.config(job, kind)
      disc = { letter: letter, folder: root, root: root, kind: kind, batch_id: job[:id],
               label: root.split('\\').last }
      row = disc.except(:root).merge(percent: 0, bytes: 0, pool: Targets.pool(cfg, disc))
      previous = job.dup
      job.delete(:message)
      disc = begin_rip(row, disc, cfg, job)
      @states[letter] = row
      @threads[letter] = Thread.new do
        process(disc, cfg)
      rescue StandardError => e
        @journal.log(e.message, letter, 'error')
        @lock.synchronize do
          finish_batch_job(job, state: 'failed', message: e.message) if job[:state] == 'running'
        end
      ensure
        @lock.synchronize do
          @states.delete(letter)
          @requests.delete(letter)
          @threads.delete(letter)
        end
      end
    rescue StandardError
      # Keep the job editable if reserving it or starting the worker failed.
      job.replace(previous) if previous
      @states.delete(letter) if letter
      raise
    end

    def mount_batch_job(job)
      mount_iso(job[:source], batch: job)
    rescue StandardError => e
      @lock.synchronize do
        raise if job[:letter]
        interrupted = @closing || @maintenance || @updating || @drain
        tries = job.fetch(:attempts, 0)
        if job.delete(:cancel)
          result = { state: 'cancelled', message: 'Cancelled by operator' }
        elsif interrupted || tries < @settings.current['retries']
          job[:attempts] = tries + 1 unless interrupted
          result = { state: 'waiting', message: "Mount retry pending · #{e.message}" }
        else
          result = { state: 'failed', message: e.message }
        end
        @batch.finish(job, result)
      end
    end

    def release_queued_image(job, image)
      letter = job[:letter]
      ejected = !image[:created] || eject_completed_image(letter, image)
      @lock.synchronize do
        return unless @images[letter].equal?(image)
        cancelled = job.delete(:cancel)
        message = cancelled ? 'Cancelled by operator' : job.delete(:error)
        state = cancelled ? 'cancelled' : 'failed'
        @journal.log(message, letter, cancelled ? 'info' : 'error')
        finish_batch_image(letter, image, { state: state, message: message }, ejected)
      end
    end

    def finish_batch_job(job, result)
      if result[:state] == 'cancelled' && @closing && !job[:cancel]
        result = { state: 'waiting', message: 'Interrupted. Will restart from the beginning.' }
      end
      job.delete(:cancel)
      @batch.finish(job, result)
    end

    def finish_batch_image(letter, image, result, released)
      job = @batch.find(image.delete(:batch_id))
      unless released
        result = result.merge(message: "#{result[:message]} · Eject ISO manually on #{letter}:")
        @states[letter].merge!(result)
        @states[letter].delete(:batch_id)
        image[:eject_failed] = true
      end
      finish_batch_job(job, result)
      # For a pre-existing Windows mount we release monitoring only.
      remove_image(letter, released && image[:created] ? 'Batch ISO ejected' : 'Batch ISO released') if released
    end
  end
end
