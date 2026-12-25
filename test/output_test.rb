# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../app/web'
require_relative 'admin_client'

class OutputTest < Minitest::Test
  include RipStation

  def setup
    @dir = Dir.mktmpdir('station names ')
    FileUtils.mkdir_p(File.join(@dir, 'config'))
    @movies = Movies.new(@dir)
    @disc = { letter: 'Z', kind: 'bluray_video', root: @dir, label: 'THE_MOVIE_2024_UHD' }
  end

  def teardown
    @web&.shutdown
    @thread&.join
    @station&.stop
    FileUtils.remove_entry(@dir)
  end

  def test_sbs_tag_works_on_both_layouts_and_only_on_3d_mkvs
    settings = Settings.new(@dir)
    disc = { kind: 'bluray_3d' }
    %w[half full].each do |layout|
      cfg = settings.validate('sbs' => layout, 'bd3d_test' => true, 'video_formats' => { 'bluray_3d' => 'mkv' })
      field, tag = layout == 'half' ? %w[bd3d_half_suffix HSBS] : %w[bd3d_suffix SBS]
      assert_equal ".TEST.3D.#{tag}.mkv", Output.suffix(cfg, disc)
      assert_equal '.TEST.custom.mkv', Output.suffix(cfg.merge(field => 'custom'), disc)
      assert_equal '.TEST.mkv', Output.suffix(cfg.merge(field => ''), disc)
      assert Output.suffix(cfg.merge('quality_series' => true), disc).end_with?(".TEST.3D.#{tag}.mkv")
      assert_equal '.iso', Output.suffix(cfg, @disc)
      assert_equal '', Output.suffix(cfg.merge('video_formats' => { 'bluray_3d' => 'mkv_2d' }), disc)
    end
    ['../folder', 'C:\file', '.sbs.mkv', 'tag.', "test\n", ' ', '..', '*', ':tag', 'A' * 25, nil].each do |bad|
      assert_raises(Problem) { settings.validate('bd3d_suffix' => bad) }
      assert_raises(Problem) { settings.validate('bd3d_half_suffix' => bad) }
    end
    tag = '.[3D-SBS]'
    File.write(File.join(@dir, "title_t00#{tag}.mkv"), 'sample')
    Output.name_titles(@dir, 'First', tag: tag)
    Output.name_titles(@dir, 'Final', previous: 'First', tag: tag)
    assert File.file?(File.join(@dir, "Final_t00#{tag}.mkv"))
  end

  def test_windows_safe_filenames
    assert_equal 'Example Film - Chapter Two (2024).iso', Output.filename('Example Film: Chapter Two (2024) - IMDb', '.iso')
    assert_equal 'Öl - Écho (2019)', Output.filename("O\u0308l / Écho? (2019) | IMDb", '')
    assert_equal 'NAME.iso', Output.filename('NAME.ISO.iso', '.iso')
    assert_equal 'Sample: Reel (2025)', Output.title('Sample: Reel (2025) - IMDb', '.iso')
    assert_equal 'Sample - Reel.TEST.mkv', Output.filename('Sample: Reel.test.mkv', '.TEST.mkv')
    assert_equal 'Kino - Neu', Output.filename("Kino\t| <\"Neu\">*?...  ", '')
    assert_equal '_CON.iso', Output.filename('CON', '.iso')
    assert_equal '_Lpt1.zip', Output.filename('Lpt1.zip', '')
    assert_equal '_com¹', Output.filename('com¹', '')
    assert_equal 'Video-A-123456789abc.partial_', Output.filename('Video-A-123456789abc.partial', '')
    assert_equal 'File (2024).iso', Output.filename("File\u202e (2024)", '.iso')
    long = Output.filename('🎬' * 180 + ' (1999)', '.iso')
    assert_operator long.encode('UTF-16LE').bytesize, :<=, 328
    assert long.end_with?(' (1999).iso')
    ['', '   ', '..', '.iso', '*?|', '../Film', '..\Film', '\\\\nas\share', 'D:\More', nil, {}, 'a' * 1001].each do |bad|
      assert_raises(Problem) { Output.filename(bad, '.iso') }
    end
  end

  def test_movie_prefix_only_changes_generated_mkv_titles_and_preserves_numbers
    files = %w[title_t00.mkv title.3D.HSBS_t101.mkv Episode.mkv title_t01.txt]
    files.each { |f| File.write(File.join(@dir, f), f) }
    Output.name_titles(@dir, 'First (2020)')
    Output.name_titles(@dir, 'Final (2024)', previous: 'First (2020)')
    expected = ['Final (2024)_t00.mkv', 'Final (2024).3D.HSBS_t101.mkv', 'Episode.mkv', 'title_t01.txt']
    assert_equal files, expected.map { |f| File.read(File.join(@dir, f)) }
  end

  def test_competing_folder_and_iso_names
    ['', '.iso', '.TEST.mkv'].each do |suffix|
      target = File.join(@dir, "Édition#{suffix}")
      outputs = 3.times.map do |i|
        source = File.join(@dir, "temporary#{i}")
        suffix.empty? ? Dir.mkdir(source) : File.write(source, i.to_s)
        Thread.new { Output.move_free(source, target, suffix) }
      end.map(&:value)
      expected = ['', ' (2)', ' (3)'].map { |number| File.join(@dir, "Édition#{number}#{suffix}") }
      assert_equal expected.sort, outputs.sort
      outputs.each_with_index { |path, i| suffix.empty? ? (assert Dir.exist?(path)) : (assert_equal i.to_s, File.read(path)) }
    end
  end

  def metadata(language, title)
    folder = File.join(@dir, 'BDMV', 'META', 'DL')
    FileUtils.mkdir_p(folder)
    File.write(File.join(folder, "bdmt_#{language}.xml"), <<~XML)
      <disclib xmlns:di="urn:bluray:discinfo">
        <di:discinfo><di:title><di:name>#{title}</di:name></di:title><di:date>2025-01-02</di:date></di:discinfo>
      </disclib>
    XML
  end

  def test_local_metadata_prioritizes_german_and_avoids_generic_and_multi_disc_guesses
    @movies.define_singleton_method(:search) { |*| raise 'unexpected network' }
    assert_equal({ suggestions: ['THE MOVIE (2024)'] }, @movies.identify(@disc, 'local'))
    metadata('eng', 'The Movie')
    assert_equal 'The Movie', @movies.identify(@disc, 'local')[:name]
    metadata('deu', 'König &amp; Prinz (1998)')
    assert_equal 'König & Prinz (1998)', @movies.identify(@disc, 'local')[:name]
    refute @movies.identify(@disc.merge(label: 'Movie_DISC_2'), 'local')[:name]
    File.write(File.join(@dir, 'BDMV', 'META', 'DL', 'bdmt_deu.xml'), '<!DOCTYPE xml><disclib/>')
    assert_equal 'The Movie', @movies.identify(@disc, 'local')[:name]
    %w[DVD_VIDEO BLU_RAY DISC_1 Disc-A123456789].each do |label|
      assert_empty @movies.identify(@disc.merge(label: label, kind: 'dvd_video'), 'tmdb')
    end
  end

  def test_tmdb_unique_exact_title_remakes_and_offline_fallback
    assert @movies.identify(@disc, 'tmdb')[:notice]
    @movies.save_token('example-token-for-local-test')
    calls = []
    films = [{ 'title' => 'Der Film', 'original_title' => 'The Movie', 'release_date' => '2024-02-14' }]
    @movies.define_singleton_method(:search) do |title, year, auth|
      calls << [title, year, auth]
      { 'results' => films.dup }
    end
    @movies.identify(@disc, 'local')
    assert_empty calls
    assert_equal 'Der Film (2024)', @movies.identify(@disc, 'tmdb')[:name]
    assert_equal ['THE MOVIE', '2024', 'example-token-for-local-test'], calls.first
    films << films.first.merge('release_date' => '1976-10-25')
    result = @movies.identify(@disc.merge(label: 'THE_MOVIE'), 'tmdb')
    refute result[:name]
    assert_equal ['Der Film (2024)', 'Der Film (1976)', 'THE MOVIE'], result[:suggestions]
    assert_equal 'Der Film (2024)', @movies.identify(@disc, 'tmdb')[:name]
    films.first['title'] = ''
    assert_equal 'The Movie (2024)', @movies.identify(@disc, 'tmdb')[:name]
    assert_nil @movies.identify(@disc.merge(label: 'SOMETHING_ELSE_2024'), 'tmdb')[:name]
    @movies.define_singleton_method(:search) { |_, _, auth| raise IOError, auth }
    metadata('deu', 'Lokaler Film')
    fallback = @movies.identify(@disc, 'tmdb')
    assert_equal 'Lokaler Film', fallback[:name]
    refute_includes fallback[:notice], 'example-token'
  end

  def imdb_movie(title, year, id = 'tt1234567')
    { 'id' => id, 'l' => title, 'y' => year, 'qid' => 'movie', 'q' => 'feature' }
  end

  def test_disc_title_is_available_before_online_search_adds_the_year
    order = []
    film = imdb_movie('The Movie', 2024)
    @movies.define_singleton_method(:search_imdb) do |_|
      order << :search
      { 'd' => [film] }
    end
    disc = @disc.merge(label: 'Disc-B4EC15F3DB')
    assert_empty @movies.identify(disc, 'imdb')
    metadata('deu', 'The Movie')
    result = @movies.identify(disc, 'imdb') { |title| order << title }
    assert_equal ['The Movie', :search], order
    assert_equal 'The Movie (2024)', result[:name]
  end

  def test_imdb_is_opt_in_and_filters_non_movies_years_and_malformed_items
    settings = Settings.new(@dir)
    %w[imdb tmdb_imdb].each do |mode|
      settings.save('movie_naming' => mode)
      assert_equal mode, Settings.new(@dir).current['movie_naming']
    end
    calls = []
    films = [
      nil, { 'id' => '/imdbpicks/guide', 'l' => 'Summer' },
      imdb_movie('A person', 2024, 'nm1234567'),
      imdb_movie('A series', 2024).merge('qid' => 'tvSeries'),
      imdb_movie('The Movie', 1976), imdb_movie('The Movie', 2024, 'tt12345678')
    ]
    @movies.define_singleton_method(:search_imdb) { |path| calls << path; { 'd' => films } }
    @movies.define_singleton_method(:search) { |*| raise 'TMDB should be off' }
    @movies.identify(@disc, 'local')
    @movies.identify(@disc, 'tmdb')
    assert_empty @movies.identify(@disc.merge(label: 'DVD_VIDEO'), 'imdb')
    assert_empty calls
    result = @movies.identify(@disc, 'imdb')
    assert_equal ['/suggestion/t/THE%20MOVIE.json'], calls
    assert_equal 'The Movie (2024)', result[:name]
    assert_equal 'IMDb', result[:source]
    assert_equal ['The Movie (2024)', 'THE MOVIE (2024)'], result[:suggestions]
    refute result[:notice]
    ambiguous = @movies.identify(@disc.merge(label: 'THE_MOVIE'), 'imdb')
    assert_equal 'The Movie (1976)', ambiguous[:name]
    assert_equal ['The Movie (1976)', 'The Movie (2024)', 'THE MOVIE'], ambiguous[:suggestions]
    metadata('deu', 'Öl / Film ? #1 &amp; Zwei')
    @movies.identify(@disc, 'imdb')
    assert_equal '/suggestion/x/%C3%96l%20%2F%20Film%20%3F%20%231%20%26%20Zwei.json', calls.last
  end

  def test_imdb_selects_the_first_movie_even_when_a_series_has_the_same_name
    films = [imdb_movie('Example Reel', 2017), imdb_movie('EXAMPLE REEL', 1990).merge('qid' => 'tvMiniSeries')]
    @movies.define_singleton_method(:search_imdb) { |_| { 'd' => films } }
    result = @movies.identify(@disc.merge(label: 'EXAMPLE REEL'), 'imdb')
    assert_equal 'Example Reel (2017)', result[:name]
    assert_equal ['Example Reel (2017)', 'EXAMPLE REEL'], result[:suggestions]
    assert_equal 'Example Reel (2017)', @movies.identify(@disc.merge(label: 'EXAMPLE_REEL_2017'), 'imdb')[:name]
    metadata('deu', 'Example Reel (2017)')
    assert_equal 'Example Reel (2017)', @movies.identify(@disc.merge(label: 'EXAMPLE_REEL_DISC_2'), 'imdb')[:name]
  end

  def test_imdb_picker_reuses_automatic_results_and_searches_by_title_and_year
    films = [
      imdb_movie('Sample Film', 1998).merge('s' => 'First cast'),
      imdb_movie('Sample Film', 2024, 'tt12345678').merge('s' => 'Second cast'),
      imdb_movie('Sample Film', nil, 'tt87654321'),
      imdb_movie('Sample Film', 2024, 'tt34567890').merge('qid' => 'tvSeries')
    ]
    calls = []
    @movies.define_singleton_method(:search_imdb) { |path| calls << path; { 'd' => films } }
    film = @movies.identify(@disc.merge(label: 'SAMPLE_FILM'), 'imdb')
    assert_equal 'Sample Film (1998)', film[:name]
    assert_equal ['Sample Film (1998)', 'Sample Film (2024)'], film[:imdb].map { |m| m[:name] }
    assert_equal 1, calls.size
    assert_equal [{ id: 'tt12345678', cast: 'Second cast', name: 'Sample Film (2024)' }],
                 @movies.imdb_choices('Sample Film (2024)')
    assert_equal '/suggestion/s/Sample%20Film.json', calls.last
    ['  ', 'a' * 241, nil, ["hello"], "Title\nYear"].each do |bad|
      assert_raises(Problem) { @movies.imdb_choices(bad) }
    end
    assert_equal 2, calls.length
  end

  def test_imdb_respects_ranking_and_limits_thumbnail_requests_to_the_image_host
    films = [
      imdb_movie('Unknown year', nil, 'tt1111111'),
      imdb_movie('A Sample Film', 2017).merge('i' => { 'imageUrl' => 'https://m.media-amazon.com/images/M/MV5abc@@._V1_.jpg' }),
      imdb_movie('Sample Film', 2018, 'tt2222222').merge('i' => { 'imageUrl' => 'https://example.org/M/image.jpg' }),
      imdb_movie('Sample Film', 2019, 'tt3333333').merge('i' => 'invalid')
    ]
    @movies.define_singleton_method(:search_imdb) { |_| { 'd' => films } }
    film = @movies.identify(@disc.merge(label: 'SAMPLE_FILM'), 'imdb')
    assert_equal 'A Sample Film (2017)', film[:name]
    assert_equal film[:name], film[:suggestions].first
    assert_equal ['MV5abc@@', nil, nil], film[:imdb].map { |m| m[:poster] }
    @movies.define_singleton_method(:download) { |uri, *| uri.to_s }
    assert_equal 'https://m.media-amazon.com/images/M/MV5abc@@._V1_UX180_.jpg', @movies.poster('MV5abc@@')
    assert_raises(Problem) { @movies.poster('../other') }
    assert_raises(Problem) { @movies.poster('https://example.org/') }
  end

  def test_movie_search_does_not_overwrite_newer_edits_or_keep_the_drive_lock
    @station = Station.new(@dir, Object.new, {}, autostart: false)
    id = SecureRandom.hex(12)
    @station.instance_variable_get(:@states)['Z'] = {
      letter: 'Z', kind: 'bluray_video', job_id: id, state: 'running', suffix: '.iso'
    }
    @station.instance_variable_set(:@movies, @movies)
    station = @station
    @movies.define_singleton_method(:imdb_choices) do |query|
      next [] if query == 'Nothing'
      station.rename(id, 'Later edit', preview: false, title: true)
      [{ name: 'Earlier search (2020)' }]
    end
    assert_raises(Problem) { @station.movie_search(id, 'Old search') }
    assert_empty @station.movie_search(id, 'Nothing')
    row = @station.snapshot[:drives].first
    assert_equal 'Later edit.iso', row[:output_name]
    assert_equal 'Later edit', row[:media_title]
    refute row.key?(:movie_search)
  end

  def test_combined_search_prefers_german_when_providers_agree_and_keeps_alternatives
    films = [imdb_movie('The Movie', 2024)]
    @movies.define_singleton_method(:search_imdb) { |_| { 'd' => films } }
    assert_equal 'IMDb', @movies.identify(@disc, 'tmdb_imdb')[:source]
    @movies.save_token('example-token-for-local-test')
    result = { 'title' => 'Der Film', 'original_title' => 'The Movie', 'release_date' => '2024-01-02' }
    @movies.define_singleton_method(:search) { |*| { 'results' => [result] } }
    both = @movies.identify(@disc, 'tmdb_imdb')
    assert_equal 'Der Film (2024)', both[:name]
    assert_equal 'TMDB + IMDb', both[:source]
    assert_equal ['Der Film (2024)', 'The Movie (2024)', 'THE MOVIE (2024)'], both[:suggestions]
    films.first['y'] = 1995
    different = @movies.identify(@disc.merge(label: 'THE_MOVIE'), 'tmdb_imdb')
    assert_equal 'The Movie (1995)', different[:name]
    assert_equal ['The Movie (1995)', 'Der Film (2024)', 'THE MOVIE'], different[:suggestions]
    @movies.define_singleton_method(:search_imdb) { |_| raise IOError, 'private response' }
    fallback = @movies.identify(@disc, 'tmdb_imdb')
    assert_equal 'Der Film (2024)', fallback[:name]
    assert_equal 'IMDb search unavailable.', fallback[:notice]
    metadata('deu', 'Lokaler Titel')
    assert_equal 'Lokaler Titel', @movies.identify(@disc, 'imdb')[:name]
  end

  def test_completed_folder_rename_over_proxy_and_untrusted_import
    source = File.join(@dir, 'Original')
    Dir.mkdir(source)
    Dir.mkdir(File.join(@dir, 'Kino'))
    File.write(File.join(source, 'Title.mkv'), 'movie')
    @station = Station.new(@dir, Object.new, {}, autostart: false)
    job = { time: Time.now.iso8601, drive: 'Z', label: 'Original', kind: 'dvd_video', state: 'completed',
            message: 'Test', duration: 1, bytes: 5, path: source, job_id: SecureRandom.hex(12), suffix: '' }
    @station.journal.finish(job)
    @web = Web.new(@station, port: 0, home: @dir)
    @thread = Thread.new { @web.start }
    http = AdminClient.setup(@web)
    proxy = { 'Content-Type' => 'application/json', 'X-RipStation' => '1', 'X-Forwarded-For' => '192.168.10.22' }
    request = { id: job[:job_id], name: 'Kino', preview: false }
    assert_equal '422', http.post('/api/rename', JSON.generate(request.merge(path: @dir)), proxy).code
    assert_equal '200', http.post('/api/rename', JSON.generate(request), proxy).code
    target = File.join(@dir, 'Kino (2)')
    assert_equal target, @station.journal.jobs.first[:path]
    assert_equal 'movie', File.read(File.join(target, 'Title.mkv'))
    assert Dir.empty?(File.join(@dir, 'Kino'))
    doc = JSON.parse(@station.export_backup(history: true, logs: false))
    refute doc['history'][0].key?('job_id')
    preview = @station.preview_backup(doc, local: true)
    @station.restore_backup(preview[:token], local: true)
    assert_equal job[:job_id], @station.journal.jobs.first[:job_id]
    doc['history'][0]['path'] = File.join(@dir, 'Kino')
    preview = @station.preview_backup(doc, local: true)
    @station.restore_backup(preview[:token], local: true)
    assert_nil @station.journal.jobs.first[:job_id]
    assert_equal '422', http.post('/api/rename', JSON.generate(request), proxy).code
    assert Dir.empty?(File.join(@dir, 'Kino'))
  end
end
