# frozen_string_literal: true

require 'rexml/document'
require_relative 'metadata_http'
require_relative 'output'

module RipStation
  # Automatic matches and manual IMDb searches share the same movie filter.
  class Movies
    include MetadataHTTP

    TOKEN = /\A[a-zA-Z0-9._~-]{20,2048}\z/
    POSTER_KEY = /[A-Za-z0-9_@=-]{1,384}/
    POSTER_URL = %r{\Ahttps://m\.media-amazon\.com/images/M/(#{POSTER_KEY})(?:\._V1_[A-Za-z0-9_,]*)?\.jpg\z}
    GENERIC = /\A(?:(?:generic|dvd|blu ?ray|video|disc|disk|volume|title|movie|bd|uhd|rom|untitled|unknown|pal|ntsc|[0-9]+) *)+\z/i

    def initialize(home)
      @file = File.join(home, 'config', 'tmdb.token')
    end

    def configured?
      !token.nil?
    end

    def save_token(value)
      raise Problem, 'Enter a TMDB API Read Access Token' unless value.is_a?(String) && value.strip.match?(TOKEN)
      temp = "#{@file}.#{SecureRandom.hex(8)}"
      File.open(temp, 'wx', 0o600) { |io| io.write(value.strip) }
      File.rename(temp, @file)
    ensure
      FileUtils.rm_f(temp) if temp
    end

    def forget_token
      File.delete(@file) if File.file?(@file)
    end

    def imdb_choices(query)
      unless query.is_a?(String) && query.strip.size.between?(1, 240) && !query.match?(/\p{Cc}/)
        raise Problem, 'Enter a movie title of up to 240 characters'
      end
      title = query.strip.tr('_', ' ').squeeze(' ')
      year = title[/ \(((?:18|19|20)\d{2})\)\z/, 1]
      title = title.delete_suffix(" (#{year})") if year
      choices(lookup('imdb', title, year))
    rescue Problem
      raise
    rescue StandardError
      raise Problem, 'IMDb search unavailable. Try again or enter a title manually.'
    end

    def poster(key)
      raise Problem unless key.is_a?(String) && key.match?(/\A#{POSTER_KEY}\z/)
      uri = URI("https://m.media-amazon.com/images/M/#{key}._V1_UX180_.jpg")
      Timeout.timeout(8) { download(uri, 'image/jpeg, image/png', 1_048_576) }
    end

    def identify(disc, mode)
      local = disc_title(disc[:root]) if !disc[:folder] && disc[:kind].start_with?('bluray')
      label = disc[:label].to_s
      # A generated identifier like Disc-123456ABCD is not a disc number.
      label = '' if label.match?(/\ADisc-[0-9A-F]{10}\z/i)
      title = local || label.tr('_.', ' ').sub(/(?: +(?:BD(?:25|50|66|100)?|UHD|4K|Blu ?ray|DVD[59]?|PAL|NTSC|GER|DEU|1080p|2160p))+\z/i, '')
      year = title[/[ (]((?:18|19|20)\d\d)\)?\z/, 1]
      title = title.sub(/ *\(?#{year}\)?\z/, '') if year
      title = title.strip.squeeze(' ')
      return {} if title.empty? || title.match?(GENERIC) || title.match?(/\ADisc-[0-9A-F]{10}\z/i)
      query = year ? "#{title} (#{year})" : title
      multi = "#{label} #{title}".match?(/(?:\A|[\W_])(?:disc|disk|dvd|cd|staffel|season|vol|d)[ ._-]*\d+|s\d\d(?:e\d+)?(?:[\W_]|\z)/i)
      result = { suggestions: [query] }
      result.merge!(name: query, source: 'Disc metadata') if local && !multi
      return result unless %w[tmdb imdb tmdb_imdb].include?(mode)

      # Show a reliable local title while the optional providers respond.
      yield result[:name] if result[:name] && block_given?
      if local && !year && (match = label.match(/\A(.+?)[ (._]((?:18|19|20)\d\d)(?:[ )._]|\z)/))
        year = match[2] if key(match[1]) == key(title)
      end
      notices = []
      matches = mode.split('_').flat_map do |source|
        lookup(source, title, year)
      rescue Problem => e
        notices << e.message
        []
      rescue StandardError
        # Never log HTTP headers, remote error text or credentials.
        notices << "#{source == 'imdb' ? 'IMDb' : 'TMDB'} search unavailable."
        []
      end
      result[:notice] = notices.join(' ') unless notices.empty?
      result[:imdb] = choices(matches) if mode.include?('imdb')
      exact = matches.select { |match| match[:exact] }
      first = result[:imdb]&.first
      # Use IMDb's ranking, including remakes and partial title searches.
      # In combined mode retain the German title for the same exact film.
      translated = first && mode == 'tmdb_imdb' && exact.any? { |m| m[:source] == 'TMDB' } &&
                   exact.any? { |m| m[:imdb] == first } && unambiguous?(exact)
      if first && !translated
        result.merge!(name: first[:name], source: 'IMDb')
      elsif translated || (!multi && unambiguous?(exact))
        result.merge!(name: exact.first[:name], source: exact.map { |m| m[:source] }.join(' + '))
      end
      # Leave room for both sources even when TMDB returns a full page.
      first_per_source = matches.uniq { |m| m[:source] }
      names = (exact + first_per_source + matches).map { |m| m[:name] }
      names.unshift(first[:name]) if first && !translated
      result[:suggestions] = names.uniq.take(6) | [query]
      result
    rescue StandardError
      (result || {}).merge(notice: 'Movie lookup unavailable. Using local titles.')
    end

    private

    def choices(matches)
      matches.filter_map { |m| m[:imdb] }.uniq { |item| item[:id] }.take(12)
    end

    def key(title)
      title.unicode_normalize.downcase(:fold).gsub(/[^\p{L}\p{N}]/, '')
    end

    def unambiguous?(exact)
      return false if exact.empty? || exact.any? { |m| !m[:year] || m[:uncertain] }
      exact.map { |m| m[:year] }.uniq.one? && exact.group_by { |m| m[:source] }.values.all?(&:one?)
    end

    def lookup(source, title, year)
      provider = source == 'imdb' ? 'IMDb' : 'TMDB'
      films, uncertain = source == 'imdb' ? imdb_titles(title, year) : tmdb_titles(title, year)
      wanted = key(title)
      films.filter_map do |names, released, details|
        titles = names.filter_map { |v| v.strip if v.is_a?(String) && !v.strip.empty? }
        next if titles.empty? || (year && year != released)
        name = titles.first
        name = "#{name} (#{released})" if released && !name.end_with?(" (#{released})")
        match = { name: name, year: released, source: provider, uncertain: uncertain,
                  exact: !wanted.empty? && titles.any? { |t| key(t) == wanted } }
        match[:imdb] = details.merge(name: name) if details && released && name.size <= 1000
        match
      end
    end

    def tmdb_titles(title, year)
      auth = token
      raise Problem, 'TMDB token missing. Check Settings on the station PC.' unless auth
      response = search(title, year, auth)
      films = response.fetch('results').map do |film|
        [film.values_at('title', 'original_title'), film['release_date'].to_s[/\A\d{4}/]]
      end
      [films, response.fetch('total_pages', 1) != 1]
    end

    def imdb_titles(title, year)
      # IMDb suggestions can also contain people, series, episodes and ads.
      # Keep the query in a single path component and filter the year locally.
      query = URI.encode_www_form_component(title).gsub('+', '%20')
      prefix = title.downcase[/\A[a-z0-9]/] || 'x'
      items = search_imdb("/suggestion/#{prefix}/#{query}.json").fetch('d')
      raise Problem, 'IMDb search unavailable.' unless items.is_a?(Array)
      series = false
      films = items.filter_map do |item|
        next unless item.is_a?(Hash) && item['id'].to_s.match?(/\Att\d{7,10}\z/)
        type = item['qid'] || item['q']
        released = item['y'].to_s[/\A(?:18|19|20)\d{2}\z/]
        if %w[tvMiniSeries tvSeries].include?(type) && (!year || year == released)
          series ||= key(item['l'].to_s) == key(title)
        end
        next unless ['movie', 'tvMovie', 'video', 'feature', 'TV movie'].include?(type)
        # Keep only an image identifier. The server builds a fixed thumbnail
        # URL and never follows an address supplied by the search response.
        image = item['i']
        poster = image['imageUrl'].to_s[POSTER_URL, 1] if image.is_a?(Hash)
        [[item['l']], released, { id: item['id'], cast: item['s'].to_s[0, 200], poster: poster }.compact]
      end
      [films, series]
    end

    def search_imdb(path)
      headers = { 'Accept' => 'application/json', 'Accept-Language' => 'de-DE,de;q=0.9,en;q=0.7' }
      Net::HTTP.start('v3.sg.media-imdb.com', 443, use_ssl: true, open_timeout: 3, read_timeout: 4, max_retries: 0) do |http|
        response = http.get(path, headers)
        raise Problem, 'IMDb search unavailable.' unless response.code == '200'
        JSON.parse(response.body)
      end
    end

    def token
      value = File.binread(@file, 2052).to_s.strip
      value if value.match?(TOKEN)
    rescue SystemCallError
      nil
    end

    def disc_title(root)
      return unless root
      dir = File.join(root, 'BDMV', 'META', 'DL')
      files = Dir.children(dir).grep(/\Abdmt_[a-z]{3}\.xml\z/i)
      files.sort_by! { |f| %w[bdmt_deu.xml bdmt_ger.xml bdmt_eng.xml].index(f.downcase) || 3 }
      files.first(6).each do |file|
        xml = File.binread(File.join(dir, file), 65_537).to_s.force_encoding('UTF-8')
        next if xml.bytesize > 65_536 || !xml.valid_encoding? || xml.match?(/<!DOCTYPE|<!ENTITY/i) || xml.include?("\0")
        # The disc publication date can differ from the film's release year.
        root_node = REXML::Document.new(xml).root
        info = root_node&.elements&.find { |e| e.name == 'discinfo' }
        title = info&.elements&.find { |e| e.name == 'title' }
        name = title&.elements&.find { |e| e.name == 'name' }&.text.to_s.strip
        return name if name.size.between?(1, 240) && !name.match?(GENERIC)
      rescue REXML::ParseException, ArgumentError, SystemCallError
        next
      end
      nil
    rescue SystemCallError
      nil
    end

    def search(title, year, auth)
      query = { query: title, language: 'de-DE', include_adult: false, primary_release_year: year }.compact
      path = '/3/search/movie?' + URI.encode_www_form(query)
      headers = { 'Authorization' => "Bearer #{auth}", 'Accept' => 'application/json' }
      Net::HTTP.start('api.themoviedb.org', 443, use_ssl: true, open_timeout: 3, read_timeout: 4, max_retries: 0) do |http|
        response = http.get(path, headers)
        raise Problem, 'TMDB rejected the read token. Check Settings on the station PC.' if response.code == '401'
        raise Problem, 'TMDB search unavailable.' unless response.code == '200'
        JSON.parse(response.body)
      end
    end
  end
end
