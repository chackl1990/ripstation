# frozen_string_literal: true

require_relative 'audio_tags'

module RipStation
  # A lookup is scoped to one rip attempt. Workers hold metadata in memory
  # and never write to the job folder, including after cancellation.
  class AlbumLookup
    def initialize(client = MusicBrainz.new)
      @client = client
      @lock = Mutex.new
    end

    def start(disc_id, count)
      return unless disc_id
      token = @lock.synchronize do
        return if @closed || [@disc_id, @count] == [disc_id, count]
        @disc_id, @count = disc_id, count
        @options, @chosen, @cover, @selected = [], nil, nil, nil
        @source = 'CUETools only · Lookup not finished'
        @token = SecureRandom.hex(12)
      end
      Thread.new do
        options = AlbumCandidates.new(disc_id, count).read(@client.disc(disc_id))
        automatic = @lock.synchronize do
          next unless @token == token
          @options = options
          if options.one?
            @source = 'MusicBrainz · Exact disc ID'
            @selected = 0
            @chosen = options.first
          else
            @source = options.empty? ? 'CUETools only · No matching release' : 'CUETools only · No album selected'
            nil
          end
        end
        load_art(token, automatic) if automatic
      rescue StandardError
        @lock.synchronize { @source = 'CUETools only · MusicBrainz unavailable' if @token == token }
      end
    end

    # Read the title and the optional picker together. A single exact
    # match is ready to display even while the cover is downloading.
    def snapshot
      @lock.synchronize do
        album = @chosen&.fetch(:album)
        choice = { id: @token, count: @options.size, selected: @selected, album: album } if @token && @options.any?
        [album, choice]
      end
    end

    def status = snapshot.last

    def options(token)
      @lock.synchronize do
        validate!(token)
        @options
      end
    end

    def thumbnail(token, release)
      album = options(token).find { |item| item[:release] == release && item[:art] }
      raise Problem, 'No matching cover' unless album
      @client.thumbnail(album[:release])
    end

    def choose(token, index)
      chosen = @lock.synchronize do
        validate!(token)
        unless index == 'cue' || (index.is_a?(Integer) && index.between?(0, @options.size - 1))
          raise Problem, 'Invalid album choice'
        end
        return if @selected == index
        @selected, @cover = index, nil
        @source = index == 'cue' ? 'CUETools only · Selected by user' : 'MusicBrainz · Selected by user'
        @chosen = index == 'cue' ? nil : @options[index]
      end
      Thread.new { load_art(token, chosen) } if chosen
    end

    # Close the selection atomically before encoding. Do not join the
    # network threads or wait for an operator, a timeout or a cover.
    def finish(tags = nil)
      @lock.synchronize do
        @token = nil
        @closed = true
        return unless tags
        unless tags.disc_id && tags.disc_id == @disc_id && tags.tracks.size == @count
          @chosen = nil
          return
        end
        tags.apply(@chosen, @source)
        @cover
      end
    end

    private

    def validate!(token)
      raise Problem, 'Album selection is closed' unless token && token == @token && @options.any?
    end

    def load_art(token, album)
      cover = @client.cover(album[:release])
      @lock.synchronize { @cover = cover if @token == token && @chosen.equal?(album) }
    rescue StandardError
      # Missing artwork does not invalidate the text tags.
      nil
    end
  end
end
