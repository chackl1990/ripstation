# frozen_string_literal: true

require 'minitest/autorun'
require 'tmpdir'
require_relative '../app/web'
require_relative 'admin_client'

class FilesTest < Minitest::Test
  include RipStation
  HEADERS = { 'X-RipStation' => '1', 'Content-Type' => 'application/json',
              'X-Forwarded-Proto' => 'https', 'X-Forwarded-For' => '192.168.10.22' }.freeze

  def setup
    @dir = Dir.mktmpdir
    @station = Station.new(@dir, Demo.new, {}, autostart: false)
    @browser = FileBrowser.new(@dir, @station)
  end

  def teardown
    @web&.shutdown
    @thread&.join
    @station.stop
    FileUtils.remove_entry(@dir)
  end

  def browse(path, type: 'folder', query: '', offset: 0)
    @browser.browse('type' => type, 'path' => path, 'query' => query, 'offset' => offset)
  end

  def test_literal_paths_folders_selections_and_server_roots
    assert browse('\\\\NAS\\')[:server]
    assert_equal 'Music', browse('//NAS', query: 'MuS')[:entries].first[:name]
    assert_equal '\\\\NAS', browse('\\\\NAS\Films')[:parent]
    image = browse('"D:\Images\Sample DVD.iso"', type: 'iso')
    assert_equal 'D:\Images', image[:path]
    assert_equal 'D:\Images\Sample DVD.iso', image[:selected]
    assert_equal 3, image[:entries].size
    assert_empty browse('D:\Images')[:entries]
    assert_equal 'D:\Programs\Sample.exe', browse('D:\Programs\Sample.exe', type: 'exe')[:selected]
    assert_equal 'D:\Rips\New [1]', @browser.mkdir('D:\Rips', 'New [1]')[:path]
    assert_includes browse('D:\Rips')[:entries], { name: 'New [1]', folder: true }
    assert_raises(Problem) { @browser.write_test('D:\Rips', 'cd') }
    assert_raises(Problem) { browse('\\\\NAS\Programs\Helper.exe', type: 'exe') }
    assert_raises(Problem) { browse('\\\\NAS', type: 'exe') }
    assert_raises(Problem) { browse('D:\Images', type: 'all') }
    assert_raises(Problem) { browse('D:\Images', offset: -1) }
    ['\\\\?', '\\\\.', '\\\\nas@SSL', 'http://example.org', '..', 'D:\Images\..', '\\\\nas\share\NUL'].each do |bad|
      assert_raises(Problem) { browse(bad) }
    end
    ['..', 'a\b', 'a/b', 'aux.txt', 'A.', 'a:b', 'a*'].each do |bad|
      assert_raises(Problem) { @browser.mkdir('D:\Rips', bad) }
    end
  end

  def test_windows_destination_listing_is_independent_of_the_iso_helper
    native = Object.new
    def native.roots = ['D:\\', 'M:\\']
    def native.mapped(path) = path.sub(/\AM:/) { '\\\\NAS\Media' }
    def native.shares(_server) = %w[Media Private]
    def native.directory?(path)
      raise 'Cannot query attributes of share roots' if path == '\\\\NAS\Media'
      !path.end_with?('.iso')
    end
    def native.each_entry(path)
      case path
      when 'D:\\', '\\\\NAS\Media'
        yield 'Videos', true, 0
        yield 'Sample.iso', false, 5_000_000_000
        yield 'Müsik [1] & More', true, 0
      when '\\\\NAS\Private'
        raise RipStation::IsoImages::PathError.new(5, 'Access denied')
      end
    end
    def native.check_access(code, target)
      raise RipStation::SmbLoginRequired.new(target) if code == 5
    end
    @browser = FileBrowser.new(@dir, Struct.new(:demo).new(false), native: native)
    assert_equal ['D:\\', 'M:\\'], browse('')[:entries].map { |entry| entry[:name] }
    assert_equal ['Müsik [1] & More', 'Videos'], browse('D:\\')[:entries].map { |entry| entry[:name] }
    assert_equal 'D:\\', browse('D:\Videos')[:parent]
    assert_empty browse('D:\Videos')[:entries]
    assert_raises(Problem) { browse('D:\Sample.iso') }
    assert browse('\\\\NAS')[:server]
    share = browse('M:\\', query: 'MÜSIK')
    assert_equal '\\\\NAS\Media', share[:path]
    assert_equal '\\\\NAS', share[:parent]
    assert_equal [{ name: 'Müsik [1] & More', folder: true }], share[:entries]
    assert_equal share, browse('//NAS/Media/', query: 'MÜSIK')
    assert_equal '\\\\NAS\Media', browse('\\\\NAS\Media\Videos')[:parent]
    denied = assert_raises(SmbLoginRequired) { browse('\\\\NAS\Private') }
    assert_equal '\\\\NAS\Private', denied.target
    image = browse('D:\Sample.iso', type: 'iso')
    assert_equal 'D:\Sample.iso', image[:selected]
    assert_equal 5_000_000_000, image[:entries].last[:bytes]
  end

  def test_shared_picker_pages_selected_files_and_restricts_file_types
    native = Object.new
    def native.mapped(path) = path
    def native.directory?(path) = path == 'D:\BDMV'
    def native.require_local!(_path) = raise(RipStation::Problem, 'Local EXE required')
    def native.each_entry(_path)
      yield 'index.bdmv', false, 96
      yield 'VIDEO_TS.IFO', false, 512
      yield 'test.exe', false, 4096
      251.times { |i| yield format('Folder %03d', i), true, 0 }
    end
    @browser = FileBrowser.new(@dir, Struct.new(:demo).new(false), native: native)
    page = browse('D:\BDMV', offset: 250)
    assert_equal 251, page[:total]
    assert_equal [{ name: 'Folder 250', folder: true }], page[:entries]
    index = browse('D:\BDMV\index.bdmv', type: 'job')
    assert_equal 250, index[:offset]
    assert_equal 252, index[:total]
    assert_equal 'D:\BDMV\index.bdmv', index[:selected]
    assert_equal 'index.bdmv', index[:entries].last[:name]
    assert_raises(Problem) { browse('D:\BDMV\index.bdmv', type: 'iso') }
    assert_raises(Problem) { browse('D:\BDMV\VIDEO_TS.IFO', type: 'job') }
    assert_raises(Problem) { browse('D:\BDMV\test.exe', type: 'exe') }
  end

  def test_mixed_folder_scan_prunes_disc_contents_and_links
    %w[Feature Stereo Ultra].each do |name|
      folder = File.join(@dir, name, 'BDMV')
      FileUtils.mkdir_p(File.join(folder, 'BACKUP'))
      header = (name == 'Ultra' ? 'INDX0300' : 'INDX0200').ljust(78, "\0")
      header[40, 4] = [34].pack('N')
      header.setbyte(44, 32) if name == 'Stereo'
      File.binwrite(File.join(folder, 'index.bdmv'), header)
      File.binwrite(File.join(folder, 'BACKUP', 'index.bdmv'), header)
      File.write(File.join(folder, 'BACKUP', 'nested.iso'), 'ignore')
    end
    dvd = File.join(@dir, 'Box', 'Disc', 'VIDEO_TS')
    FileUtils.mkdir_p(dvd)
    File.write(File.join(dvd, 'VIDEO_TS.IFO'), 'DVD')
    File.write(File.join(@dir, 'Movie.ISO'), 'iso')
    File.symlink(@dir, File.join(@dir, 'Box', 'Loop')) unless Gem.win_platform?
    FileUtils.mkdir_p(File.join(@dir, 'Broken', 'BDMV', 'BACKUP'))
    File.write(File.join(@dir, 'Broken', 'BDMV', 'BACKUP', 'index.bdmv'), 'incomplete')
    rows = DiscFolders.scan(@dir, true, 5)
    assert_equal %w[Disc Feature Movie.ISO Stereo Ultra], rows.map { |row| File.basename(row[:source]) }
    assert_equal ['dvd_video', 'bluray_video', nil, 'bluray_3d', 'bluray_uhd'], rows.map { |row| row[:folder_kind] }
    assert_equal [rows[2]], DiscFolders.scan(@dir, false, 5)
    assert_equal [rows[1]], DiscFolders.scan(rows[1][:source], false, 1)
    assert_raises(Problem) { DiscFolders.scan(@dir, true, 4) }
  end

  def test_smb_authentication_from_proxy_is_encrypted_and_does_not_store_secrets
    @web = Web.new(@station, port: 0, home: @dir)
    @thread = Thread.new { @web.start }
    http = AdminClient.setup(@web)
    guest = Net::HTTP.new('127.0.0.1', @web.port, nil)
    credentials = { target: '\\\\Studio\Music', user: 'test-account', password: 'üñî-test-password', remember: true }
    payload = JSON.generate(credentials)
    assert_equal '401', guest.get('/api/smb/discover').code
    %w[files/browse files/check files/sources files/mkdir smb/bookmark smb/connect test admin/block admin/unblock].each do |path|
      assert_equal '401', guest.post("/api/#{path}", '{}', HEADERS).code
    end
    post = ->(path, params) { http.post("/api/#{path}", JSON.generate(params), HEADERS) }
    raw = Net::HTTP::Post.new('/api/smb/connect', HEADERS)
    raw.body = payload
    assert_equal '422', http.request(raw).code
    data = { path: '\\\\Studio\Music\Album', type: 'folder', query: '', offset: 0 }
    denied = post.call('files/browse', data)
    assert_equal '422', denied.code
    assert_equal credentials[:target], JSON.parse(denied.body)['smb']
    assert_equal '422', post.call('smb/connect', credentials.merge(target: 'C:\Rips')).code
    assert_equal '422', post.call('smb/connect', credentials.merge(target: '\\\\Studio\Music\Album')).code
    reply = post.call('smb/connect', credentials)
    assert_equal '200', reply.code
    assert_equal '200', post.call('files/browse', data).code
    assert_equal '200', post.call('smb/bookmark', host: 'studio', name: 'Home NAS').code
    stored = File.binread(File.join(@dir, 'config', 'nas.json'))
    assert_equal({ 'studio' => 'Home NAS' }, JSON.parse(stored))
    restored = FileBrowser.new(@dir, @station)
    assert_equal 'Home NAS', restored.network[:saved]['studio']
    assert_raises(SmbLoginRequired) { restored.check_files(['\\\\Studio\Music\Test.iso']) }
    backup = @station.export_backup(history: true, logs: true)
    [reply.body, backup, stored, http.get('/api/settings').body].each do |value|
      refute_includes value.b, credentials[:password].b
      refute_includes value, credentials[:user]
    end
    assert_equal '200', post.call('smb/bookmark', host: 'studio', name: nil).code
    assert_empty JSON.parse(File.read(File.join(@dir, 'config', 'nas.json')))
  end

  def test_credentials_pass_only_to_windows_and_only_remember_on_request
    native = Object.new
    calls = []
    native.define_singleton_method(:mapped) { |path| path }
    native.define_singleton_method(:connect) do |target, user, password, remember|
      calls << [target, user, password.bytesize, remember]
      raise RipStation::Problem, 'Windows 1219' if target.end_with?('Other')
    end
    browser = FileBrowser.new(@dir, Struct.new(:demo).new(false), native: native)
    [false, true].each do |remember|
      password = +'temporary'
      browser.connect('target' => '\\\\NAS', 'user' => 'Station', 'password' => password, 'remember' => remember)
      assert_empty password
      assert_equal ['\\\\NAS', 'Station', 9, remember], calls.last
    end
    error = assert_raises(Problem) do
      browser.connect('target' => '\\\\Other', 'user' => 'Station', 'password' => 'temporary', 'remember' => true)
    end
    assert_match(/1219/, error.message)
    assert_equal({ 'nas' => 'NAS' }, browser.network[:saved])
  end

  def test_write_test_verifies_bytes_and_cleans_up_on_error
    Dir.mktmpdir do |dir|
      result = Targets.probe_write(dir)
      assert_equal 1_048_576, result[:bytes]
      assert_operator result[:speed], :>, 0
      assert_empty Dir.children(dir)
      reader = Object.new
      def reader.binread(*) = 'damaged'
      assert_raises(Problem) { Targets.probe_write(dir, reader: reader) }
      assert_empty Dir.children(dir)
    end
  end
end
