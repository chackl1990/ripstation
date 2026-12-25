# frozen_string_literal: true

require_relative 'album_lookup'
require_relative 'audio_art'

module RipStation
  module AudioTracks
    def album_tags(first)
      tags = AudioTags.new(first.sheet, first.music_id)
      image = @album_lookup&.finish(tags)
      check!
      cover = front_cover(image) if image
      status = if cover
                 'Cover Art Archive · Embedded in each track and saved as cover.jpg'
               elsif @cfg['audio_metadata']
                 'No matching cover available'
               else
                 'Online lookup off'
               end
      @audio_report.album(tags)
      @audio_report.section('Music tags', 'Source' => tags.source, 'Front cover' => status, 'Date' => tags.extra[:date],
                            'Genre' => tags.extra[:genre], 'Disc' => tags.extra[:disc], 'MusicBrainz release' => tags.release)
      @audio_report.section('Track list', tags.tracks.each_index.to_h do |i|
        fields = tags.for_track(i)
        ["Track #{tags.tracks[i][:number]}", [fields[:artist], fields[:title]].compact.join(' · ')]
      end)
      @progress.call(audio_report: @audio_report.snapshot)
      [tags, cover]
    end

    def front_cover(data)
      codec = if data.start_with?("\xff\xd8\xff".b)
                'mjpeg'
              elsif data.start_with?("\x89PNG\r\n\x1a\n".b)
                'png'
              end
      return unless codec
      check!
      # Use a fixed decoder and file input only. Convert the thumbnail once
      # so that every player receives the same bounded JPEG.
      input = File.join(@partial, 'front.image')
      output = File.join(@partial, 'cover.jpg')
      File.binwrite(input, data)
      args = [@tools[:ffmpeg], '-nostdin', '-v', 'error', '-xerror', '-n', '-protocol_whitelist', 'file',
              '-f', 'image2', '-pattern_type', 'none', '-max_pixels', '16777216', '-c:v', codec, '-i', input,
              '-map_metadata', '-1', '-frames:v', '1', '-vf', "scale='min(640,iw)':'min(640,ih)':force_original_aspect_ratio=decrease",
              '-c:v', 'mjpeg', '-q:v', '2', '-threads', '1', '-update', '1', output]
      execute(args, @partial, quiet: true) { File.size?(output) }
      output if File.size?(output)
    rescue Cancelled
      raise
    rescue StandardError
      @log.call('Cover unavailable. Saving audio with text tags.')
      nil
    end

    def encode_audio(first, wav)
      detected, cover = album_tags(first)
      tracks = File.join(@partial, 'tracks')
      sectors = first.wave.bytes / AudioWave::SECTOR
      loop do
        check!
        title = @album_title&.call
        tags = detected.dup
        tags.album = title if title
        target = File.join(@dir, title ? Output.filename(title, '') : Targets.clean(tags.album || @disc[:label]))
        encoding = AudioEncoding.new(@automation.call)
        @audio_report.album(tags, edited: !!title)
        @audio_report.output = encoding
        @progress.call(phase: "Encoding tracks · #{encoding.name}", path: target, percent: 90,
                       audio_report: @audio_report.snapshot, position: 0, timing: { total: sectors })
        Dir.mkdir(tracks)
        bytes = encode_tracks(tracks, encoding, wav, tags, cover, title, sectors)
        if bytes && encoding.current?(@automation.call) && @album_title&.call(seal: true, expected: title) == title
          return finish_album(tracks, target, bytes, tags.tracks.size)
        end
        # Reuse the selected WAV. Never mix titles or formats in one album.
        @log.call('Audio settings or album title changed. Re-encoding tracks from the selected WAV.')
        FileUtils.remove_entry(tracks)
      end
    end

    # From here on the album, cover and report are complete. A failed
    # directory move must never reach the station's whole-job retry loop.
    def finish_album(tracks, target, bytes, count)
      attempts = 0
      @progress.call(phase: 'Moving finished album', bytes: bytes, speed: 0, eta: nil)
      begin
        path = finish_output(tracks, target)
      rescue Cancelled, Conflict
        raise
      rescue SystemCallError, Problem => e
        limit = @automation.call.fetch('retries')
        raise if attempts >= limit
        attempts += 1
        phase = "Album move retry #{attempts} of #{limit} in #{Task::RETRY_SECONDS} seconds"
        @log.call("#{e.message} · #{phase}")
        @progress.call(phase: phase, speed: 0, eta: nil)
        wait_with_cancel(Task::RETRY_SECONDS)
        raise if attempts > @automation.call.fetch('retries')
        retry
      end
      @published = true
      { state: 'completed', path: path, bytes: bytes, audio_warning: @audio_warning,
        message: "#{count} tracks saved · #{@audio_report.snapshot[:summary]}" }
    rescue SystemCallError, Problem => e
      @retained_tracks = tracks
      path = Gem.win_platform? ? tracks.tr('/', '\\') : tracks
      state = e.is_a?(Cancelled) ? 'cancelled' : 'failed'
      @log.call("Finished tracks kept at #{path}")
      { state: state, path: path, bytes: bytes, tracks_retained: true, audio_warning: true,
        message: "Album move #{state} · Finished tracks kept · #{e.message}" }
    end

    def encode_tracks(tracks, encoding, wav, tags, cover, title, sectors)
      format = encoding.id
      jpeg = File.binread(cover) if cover && %w[wav wavpack opus vorbis wma].include?(format)
      metadata = AudioArt.ogg_metadata(@partial, jpeg) if jpeg && %w[opus vorbis].include?(format)
      picture = cover && !jpeg
      bytes = 0
      tags.tracks.each_with_index do |track, i|
        check!
        return unless encoding.current?(@automation.call) && @album_title&.call == title
        fields = tags.for_track(i)
        filename = File.join(tracks, track_filename(track[:number], fields, encoding.extension))
        args = [@tools[:ffmpeg], '-nostdin', '-v', 'error', '-xerror', '-n', '-progress', 'pipe:1',
                '-ss', seconds(track[:frame]), '-i', wav]
        args += ['-i', cover] if picture
        args += ['-f', 'ffmetadata', '-i', metadata] if metadata
        args += ['-map', '0:a:0', '-map_metadata', metadata ? '1' : '-1']
        following = tags.tracks[i + 1]
        args += encoding.filters(following && (following[:frame] - track[:frame]) * 588)
        if picture
          args += ['-map', '1:v:0', '-c:v', 'copy', '-disposition:v:0', 'attached_pic',
                   '-metadata:s:v:0', 'title=Front cover', '-metadata:s:v:0', 'comment=Cover (front)']
        end
        fields.each { |k, v| args += ['-metadata', "#{k}=#{v}"] } unless format == 'wav'
        # FFmpeg's output clock restarts at each track. Measure continuous
        # album time at 75 CD sectors per second, including the last track.
        limit = following ? following[:frame] : sectors
        execute(args + encoding.args + [filename], @partial, quiet: true) do |tail|
          size = File.size?(filename).to_i
          micros = tail.scan(/^out_time_us=(\d+)/).last&.first
          if micros
            position = [track[:frame] + micros.to_i * 75 / 1_000_000.0, limit].min
            @progress.call(position: position, percent: 90.0 + 9.9 * position / sectors, bytes: bytes + size)
          end
          [size, micros]
        end
        raise Problem, 'Empty audio track' unless File.size(filename) > 44
        WaveTags.write(filename, fields, jpeg) if format == 'wav'
        AudioArt.wavpack(filename, jpeg) if jpeg && format == 'wavpack'
        AudioArt.wma(filename, jpeg) if jpeg && format == 'wma'
        bytes += File.size(filename)
        @progress.call(position: limit, percent: 90.0 + 9.9 * limit / sectors, bytes: bytes)
      end
      FileUtils.copy_file(cover, File.join(tracks, 'cover.jpg')) if cover
      @audio_report.write(tracks)
      bytes
    end

    def track_filename(number, fields, extension)
      # Leave room for both parts and the extension on NAS filesystems
      # with a 255-byte name limit. Keep the original text in the tags.
      artist, title = [fields.fetch(:artist, 'Unknown Artist'), fields.fetch(:title)].map do |value|
        Targets.clean(value).byteslice(0, 120).scrub('').rstrip
      end
      "#{number} - #{artist} - #{title}.#{extension}"
    end

    def seconds(frames)
      format('%.9f', frames / 75.0)
    end
  end
end
