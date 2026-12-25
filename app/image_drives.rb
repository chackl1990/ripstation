# frozen_string_literal: true

require_relative 'iso_images'

module RipStation
  # Temporary Windows volumes share the normal monitor, queue and rip code.
  # Only an image attached by this station is eligible for automatic removal.
  module ImageDrives
    def browse_isos(folder, offset)
      path = IsoImages.path(folder, folder: true)
      raise Problem, 'Invalid folder offset' unless offset.is_a?(Integer) && offset.between?(0, 10_000_000)
      page = @device.browse_isos(path, offset)
      if path.empty?
        mounted = @device.mounted_drives
        page[:other_drives] = @lock.synchronize { mounted - @states.keys }
      end
      page
    end

    def mount_iso(raw, batch: nil)
      path = IsoImages.path(raw)
      change_image(:mount) do
        @lock.synchronize do
          raise Problem, 'An update or shutdown is pending' if @updating || @drain
          existing = @images.find { |_, image| image[:path].casecmp?(path) }
          raise Problem, "ISO already monitored on #{existing.first}:" if existing
        end
        image = @device.mount_iso(path)
        letter = image.fetch(:letter)
        @lock.synchronize do
          if @images.key?(letter) || @batch.drive_job(letter) || (@states[letter] && (busy?(letter) || @states[letter][:mounted]))
            raise Problem, "Drive #{letter}: is already monitored"
          end
          if batch
            batch.merge!(letter: letter, state: 'queued')
            batch.delete(:message)
            image = image.merge(batch_id: batch[:id], attached: clock)
          end
          @images[letter] = image
          @states[letter] = { letter: letter, state: 'checking', mounted: true }
          @requests.delete(letter)
          @resume_discs.delete(letter)
          @journal.log("ISO mounted · #{image[:path]}", letter)
          reconcile
          @batch.save if batch
          { letter: letter, paused: @paused, created: image[:created] }
        end
      end
    end

    def iso_image(letter)
      @lock.synchronize { check_image_drive(letter) }
      @device.iso_image(letter)
    end

    def eject_iso(letter, raw)
      path = IsoImages.path(raw)
      change_image(letter) do
        @lock.synchronize do
          check_image_drive(letter)
          if (image = @images[letter]) && !image[:path].casecmp?(path)
            raise Problem, 'The mounted ISO changed. Refresh the dashboard.'
          end
        end
        # The Windows helper checks both the volume letter and the image
        # path again, even if the user left the confirmation dialog open.
        @device.unmount_iso(letter, path)
        @lock.synchronize { remove_image(letter, 'ISO ejected') }
      end
    end

    private

    # Check the backing file at job start and on a retry. The per-block
    # identity checks during a network copy use the native drive probes.
    def verify_image!(disc)
      letter = disc.fetch(:letter)
      return if @device.iso_image(letter).fetch(:path).casecmp?(disc[:image_path])
      @lock.synchronize { @images.fetch(letter)[:replaced] = true }
      raise Conflict, 'Windows replaced the mounted ISO. Select the new image again.'
    end

    def check_image_drive(letter)
      raise Problem, 'Choose an ISO drive' unless letter.is_a?(String) && letter.match?(/\A[A-Z]\z/)
      row = @states[letter]
      raise Problem, 'Cancel the ISO job from Jobs first' if @images[letter]&.dig(:batch_id)
      raise Problem, 'Remove pending drive tests in Jobs first' if @batch.drive_job(letter)
      raise Problem, 'Finish or cancel the rip before ejecting the ISO' if row && row[:state] == 'running'
      raise Problem, 'Not an ISO drive' if row && !row[:mounted] && !@images[letter]
    end

    # Serialize drive-letter changes without holding the station lock over
    # a network or PowerShell operation. Other drives can keep ripping.
    def change_image(action)
      @image_lock.synchronize do
        @lock.synchronize do
          raise Problem, 'Station is stopping' if @closing || @maintenance
          @image_action = action
        end
        begin
          yield
        ensure
          @lock.synchronize { @image_action = nil }
        end
      end
    rescue StandardError => e
      @journal.log("ISO operation failed · #{e.message}", action == :mount ? nil : action, 'error')
      raise
    end

    def remove_image(letter, message)
      # A user may have explicitly enabled a Windows-mounted volume in
      # Drives. Remove that selection only on confirmed manual ejection.
      if !@images.key?(letter) && @states[letter]&.dig(:mounted)
        cfg = @settings.current
        @settings.save(cfg.merge('drives' => cfg['drives'] - [letter]))
      end
      if (id = @images[letter]&.dig(:batch_id))
        @batch.finish(@batch.find(id), state: 'failed', message: message)
      end
      @images.delete(letter)
      @requests.delete(letter)
      @resume_discs.delete(letter)
      @states.delete(letter)
      @journal.log(message, letter)
      reconcile unless @closing
    end

    def eject_completed_image(letter, image)
      @image_lock.synchronize do
        @device.unmount_iso(letter, image.fetch(:path))
      end
      true
    rescue StandardError => e
      @journal.log("Automatic ISO eject failed · #{e.message}", letter, 'warning')
      false
    end
  end
end
