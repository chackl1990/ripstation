# frozen_string_literal: true

require 'digest/sha1'
require_relative 'metadata_http'

module RipStation
  # Look up only the exact physical CD. The release title alone cannot
  # identify a disc in a box set, a compilation or a particular pressing.
  class MusicBrainz
    include MetadataHTTP

    THROTTLE = Mutex.new
    MBID = /\A[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}\z/
    INCLUDES = 'artist-credits+recordings+release-groups+labels+isrcs+genres'

    def self.disc_id(starts, lead_out)
      # MusicBrainz Disc ID format, also used by CUETools CDImageLayout.
      toc = format('01%02X%08X', starts.size, lead_out + 150)
      starts.each { |sector| toc << format('%08X', sector + 150) }
      Digest::SHA1.base64digest(toc.ljust(804, '0')).tr('+/=', '._-')
    end

    # Windows CDROM_TOC has MSF addresses including the 150-sector lead-in.
    # A trailing data session includes a 152-second gap after the audio.
    def self.from_toc(toc)
      return unless toc && toc.bytesize >= 20 && toc.getbyte(2) == 1
      count = toc.getbyte(3)
      return unless count.between?(1, 99) && toc.bytesize >= 4 + 8 * (count + 1)
      audio = (0...count).select { |i| (toc.getbyte(5 + i * 8) & 4).zero? }
      return if audio.empty?
      positions = (0..count).map do |n|
        m, s, f = toc.byteslice(9 + n * 8, 3).unpack('C3')
        return if s >= 60 || f >= 75
        (m * 60 + s) * 75 + f - 150
      end
      last = audio.last + 1
      lead_out = positions[last] - (last == count ? 0 : 152 * 75)
      return if positions.first.negative? || lead_out <= positions[last - 1] ||
                positions.each_cons(2).any? { |a, b| b <= a }
      [disc_id(positions.take(last), lead_out), audio.size]
    end

    def self.throttle
      THROTTLE.synchronize do
        delay = @next_request.to_f - Process.clock_gettime(Process::CLOCK_MONOTONIC)
        sleep delay if delay.positive?
        @next_request = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 1.1
      end
    end

    def disc(id)
      raise Problem unless id.match?(/\A[A-Za-z0-9._]{27}-\z/)
      self.class.throttle
      uri = URI("https://musicbrainz.org/ws/2/discid/#{id}?fmt=json&cdstubs=no&inc=#{INCLUDES}")
      body = Timeout.timeout(16) { download(uri, 'application/json', 8_388_608) }
      JSON.parse(body) if body
    end

    def cover(release)
      raise Problem unless MBID.match?(release)
      uri = URI("https://coverartarchive.org/release/#{release}/front-500")
      Timeout.timeout(20) { download(uri, 'image/jpeg, image/png', 5_242_880, 4) }
    end

    def thumbnail(release)
      raise Problem unless MBID.match?(release)
      uri = URI("https://coverartarchive.org/release/#{release}/front-250")
      Timeout.timeout(10) { download(uri, 'image/jpeg, image/png', 1_048_576, 4) }
    end
  end
end
