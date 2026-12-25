# frozen_string_literal: true

require_relative 'music_brainz'

module RipStation
  # Online metadata may supply names and tags, never track boundaries.
  class AudioTags
    attr_reader :artist, :tracks, :source, :release, :disc_id, :extra
    attr_accessor :album

    def initialize(sheet, disc_id)
      @album, @artist, @tracks = sheet.album, sheet.artist, sheet.tracks
      @disc_id = disc_id
      @extra = { date: sheet.date, genre: sheet.genre }
      @source = 'CUETools only'
    end

    def apply(chosen, source)
      @source = source
      return unless chosen
      @album, @release = chosen.values_at(:album, :release)
      @artist = chosen[:artist] || @artist
      @extra = @extra.merge(chosen[:extra].compact)
      @tracks = @tracks.zip(chosen[:tracks]).map do |local, song|
        local.merge(song.compact).merge(isrc: local[:isrc] || song[:isrc])
      end
    end

    def for_track(index)
      track = @tracks.fetch(index)
      @extra.merge(title: track[:title] || "Track #{track[:number]}", album: @album,
                   artist: track[:artist] || @artist, album_artist: @artist,
                   track: "#{index + 1}/#{@tracks.length}", isrc: track[:isrc],
                   'MusicBrainz Album Id' => @release, 'MusicBrainz Disc Id' => @disc_id,
                   'MusicBrainz Track Id' => track[:recording]).compact
    end
  end

  class AlbumCandidates
    def initialize(id, count)
      @disc_id, @count = id, count
    end

    def read(response)
      return [] unless response && response['id'] == @disc_id
      response.fetch('releases').flat_map { |release| candidates(release) }
              .uniq { |item| item.values_at(:release, :disc) }
    end

    private

    def text(value)
      return unless value.is_a?(String)
      str = value.gsub(/[[:cntrl:]]/, ' ').strip
      str[0, 300] unless str.empty?
    end

    def credit(item)
      text(Array(item['artist-credit']).map do |c|
        (c['name'] || c.dig('artist', 'name')).to_s + c['joinphrase'].to_s
      end.join)
    end

    def candidates(release)
      album = text(release['title'])
      return [] unless album && release['id'].to_s.match?(MusicBrainz::MBID)
      artist = credit(release)
      media = release.fetch('media')
      media.filter_map do |medium|
        next unless Array(medium['discs']).any? { |disc| disc['id'] == @disc_id }
        songs = Array(medium['tracks']).sort_by { |song| song['position'] }
        next unless songs.size == @count && songs.map { |s| s['position'] } == (1..songs.size).to_a
        tracks = songs.map do |song|
          recording = song['recording'] || {}
          codes = Array(recording['isrcs']).grep(/\A[A-Z0-9]{12}\z/)
          { title: text(song['title']) || text(recording['title']),
            artist: credit(song) || credit(recording),
            isrc: (codes.first if codes.one?), recording: text(recording['id']) }
        end
        genres = Array(release['genres']) + Array(release.dig('release-group', 'genres'))
        genre = genres.max_by { |g| g['count'].to_i }
        label = Array(release['label-info']).first || {}
        extra = { date: text(release['date']), genre: text(genre&.fetch('name', nil)),
                  disc: "#{medium.fetch('position')}/#{media.size}", publisher: text(label.dig('label', 'name')),
                  catalog_number: text(label['catalog-number']), barcode: text(release['barcode']) }
        # A partial release response can omit cover metadata. Let the
        # archive answer unless MusicBrainz explicitly rules out a front.
        { country: text(release['country']), disc: extra[:disc], art: release.dig('cover-art-archive', 'front') != false,
          album: album, artist: artist, tracks: tracks, extra: extra, release: release['id'] }
      end
    end
  end
end
