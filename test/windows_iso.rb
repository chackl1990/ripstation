# frozen_string_literal: true

require 'tmpdir'
require_relative '../app/iso_images'
require_relative '../app/file_browser'
require_relative '../app/windows_smb'
require_relative '../app/rip'

# Write an ISO 9660 image with a single text file. The Windows test needs
# no optical hardware, downloaded media, or additional image authoring app.
def sample_iso(path)
  block = 2048
  blocks = 512
  iso = "\0".b * (block * blocks)
  content = "RipStation test image\r\n"
  record = lambda do |sector, length, flags, name|
    size = 33 + name.bytesize
    size += 1 if size.odd?
    entry = [size, 0, sector, sector, length, length].pack('CCVNVN')
    entry << [126, 1, 1, 0, 0, 0, 0, flags, 0, 0, 1, 1, name.bytesize].pack('C10vnC')
    (entry << name).ljust(size, "\0")
  end
  root = record.call(20, block, 2, "\0")
  volume = "\0".b * block
  volume[0, 7] = "\1CD001\1"
  volume[8, 64] = 'WIN32'.ljust(32) + 'RIPSTATION'.ljust(32)
  volume[80, 8] = [blocks, blocks].pack('VN')
  volume[120, 20] = [1, 1, 1, 1, block, block, 10, 10].pack('vnvnvnVN')
  volume[140, 4] = [18].pack('V')
  volume[148, 4] = [19].pack('N')
  volume[156, 34] = root
  volume[190, 623] = ' ' * 623
  volume[813, 68] = "2026010100000000\0" * 2 + "0000000000000000\0" * 2
  volume.setbyte(881, 1)
  iso[16 * block, block] = volume
  iso[17 * block, 7] = "\xffCD001\1".b
  iso[18 * block, 10] = [1, 0, 20, 1, 0, 0].pack('CCVvCC')
  iso[19 * block, 10] = [1, 0, 20, 1, 0, 0].pack('CCNnCC')
  directory = root + record.call(20, block, 2, "\1") + record.call(21, content.bytesize, 0, 'TEST.TXT;1')
  iso[20 * block, directory.bytesize] = directory
  iso[21 * block, content.bytesize] = content
  File.binwrite(path, iso)
  content
end

def test_smb_bindings
  # Exercise the actual native structs without opening a network connection
  # or writing a credential on the runner.
  driver = RipStation::WindowsSmb.clone
  def driver.connect_share(resource, secret, account, flags)
    raise 'Unexpected SMB target' unless read_wide(resource[:remote]) == '\\\\NAS\IPC$'
    raise 'Expected a temporary connection' unless flags == 4 && resource[:local].null?
    raise 'Incorrect Windows connection input' unless read_wide(secret) == 'tëst' && read_wide(account) == 'User'
    0
  end
  def driver.write_credential(cred, flags)
    raise 'Unexpected credential' unless flags.zero? && cred[:type] == 2 && cred[:persist] == 2
    raise 'Unexpected credential target' unless read_wide(cred[:target]) == 'NAS' && read_wide(cred[:user]) == 'User'
    raise 'Invalid credential blob' unless cred[:blob].read_bytes(cred[:size]) == 'tëst'.encode('UTF-16LE').b
    @written = true
    1
  end
  driver.connect('\\\\NAS', 'User', 'tëst', false)
  raise 'Unexpected credential write' if driver.instance_variable_get(:@written)
  driver.connect('\\\\NAS', 'User', 'tëst', true)
  raise 'Missing credential write' unless driver.instance_variable_get(:@written)
end

def test_native_iso_files(dir)
  source = File.join(dir, 'Reader input.bin')
  cfg = RipStation::DEFAULTS.merge('paths' => { 'cd' => dir }, 'iso_min_percent' => 98.99)
  disc = { kind: 'cd', label: 'Reader test', source: source, size: 100 * 2048 }
  run = lambda do |settings|
    RipStation::Task.new({}, disc, settings, -> { false }, ->(line) { puts line }) { |_| }.run
  end
  File.binwrite(source, Random.bytes(99 * 2048))
  short = run.call(cfg)
  raise 'Clean EOF was lost' unless short[:size_warning] && File.binread(short[:path]) == File.binread(source)
  begin
    run.call(cfg.merge('iso_min_percent' => 99))
    raise 'Accepted a short ISO exactly at the threshold'
  rescue RipStation::Problem => e
    raise unless e.message.include?('Size mismatch')
  end
  # A non-sector-aligned final read is an error, even above the threshold.
  File.open(source, 'ab') { |f| f.write('x') }
  begin
    run.call(cfg)
    raise 'Accepted an incomplete sector'
  rescue RipStation::DiscReadFailed => e
    raise unless e.message.include?('Incomplete disc sector')
  end
  raise 'Unexpected ISO after failure' unless Dir.children(dir).grep(/\.iso$|\.partial$/).size == 1
  puts 'Windows Reader clean EOF, strict threshold and incomplete sector checks passed.'
end

def test_windows_iso
  test_smb_bindings
  require_relative '../app/windows'
  windows = RipStation::Windows.new
  Dir.mktmpdir('ISO reader ') { |tmp| test_native_iso_files(tmp) }
  # Use a long path in the checkout. On Windows the system temp directory
  # can contain an 8.3 alias while the Storage API reports the long name.
  dir = Dir.mktmpdir('RipStation ISO ', __dir__)
  path = File.join(dir, 'Example & Test [1].iso').tr('/', '\\')
  content = sample_iso(path)
  File.write(File.join(dir, 'other.txt'), 'hidden')
  listing = windows.browse_isos(dir.tr('/', '\\'), 0)
  raise 'Unexpected file listing' unless listing[:entries].map { |file| file[:name] } == [File.basename(path)]
  browser = RipStation::FileBrowser.new(dir, Struct.new(:demo).new(false))
  view = { 'type' => 'iso', 'offset' => 0, 'query' => '', 'path' => path }
  selected = browser.browse(view)
  raise 'Pasted ISO not selected' unless selected[:selected].casecmp?(path)
  local = dir.tr('/', '\\')
  output = browser.mkdir(local, 'New [1]')[:path]
  folders = view.merge('type' => 'folder', 'path' => local)
  dirs = browser.browse(folders.merge('query' => 'new'))
  raise 'Folder filter failed' unless dirs[:entries].map { |row| row[:name] } == ['New [1]']
  empty = browser.browse(folders.merge('path' => output + '\\'))
  raise 'Cannot select empty destination' unless empty[:entries] == [] && empty[:parent] == local && empty[:path] == output
  child = browser.mkdir(output, 'Ziel für Musik & Filme')[:path]
  items = browser.browse(folders.merge('path' => output, 'query' => 'FÜR'))
  raise 'Unicode destination missing' unless items[:entries] == [{ name: 'Ziel für Musik & Filme', folder: true }]
  Dir.rmdir(child)
  # Exercise the fallback for a lost Windows error code without requiring
  # a thread switch to occur at a particular instant.
  interrupted = RipStation::WindowsSmb.clone
  def interrupted.find_entries(_path, entries)
    entries['stale'] = [true, 0]
    false
  end
  fallback = RipStation::FileBrowser.new(dir, Struct.new(:demo).new(false), native: interrupted)
  raise 'Incorrect directory after interrupted listing' unless fallback.browse(folders) == browser.browse(folders)
  begin
    browser.browse(folders.merge('path' => child))
    raise 'Missing destination treated as an empty folder'
  rescue Errno::ENOENT
    # File.stat preserves the missing path even during concurrent requests.
  end
  write = browser.write_test(output, 'cd')
  raise 'Write probe failed' unless write[:free].positive? && write[:bytes] == 1_048_576 && Dir.empty?(output)
  exe = File.join(dir, 'Example.exe').tr('/', '\\')
  File.binwrite(exe, 'sample')
  program = browser.browse(view.merge('type' => 'exe', 'path' => exe))
  raise 'Local EXE not selectable' unless program[:selected].casecmp?(exe)
  raise 'Network EXE accepted' if RipStation::WindowsSmb.local_drive?('\\\\server\share\Example.exe')
  raise 'Incorrect Windows bindings' unless RipStation::WindowsSmb::Credential.size == 80 &&
                                            RipStation::WindowsSmb::Share.size == 24 &&
                                            RipStation::WindowsSmb::FindData.size == 592 &&
                                            RipStation::WindowsSmb::FindData.offset_of(:name) == 44 &&
                                            RipStation::WindowsSmb::Resource.size == 48
  # Exercise the native picker with no mounted media.
  movies = File.join(dir, 'Movies & Test [1]')
  bd = File.join(movies, 'Sample 3D (2024)', 'BDMV')
  dvd = File.join(movies, 'Box', 'Disc', 'VIDEO_TS')
  [bd, dvd].each { |folder| FileUtils.mkdir_p(folder) }
  index = File.join(bd, 'index.bdmv').tr('/', '\\')
  ifo = File.join(dvd, 'VIDEO_TS.IFO').tr('/', '\\')
  header = 'INDX0200'.ljust(78, "\0")
  header[40, 4] = [34].pack('N')
  header.setbyte(44, 32)
  File.binwrite(index, header)
  File.write(ifo, 'fixture')
  [index, ifo].each do |file|
    entry = browser.browse(view.merge('type' => 'job', 'path' => file))
    raise 'Index not selectable' unless entry[:selected].casecmp?(file) && entry[:entries].size == 1
  end
  sources = browser.job_sources([local, index, bd, dvd, ifo], true).fetch(:sources)
  raise 'Duplicate or missing folder jobs' unless sources.size == 3 && sources.first[:source].casecmp?(path)
  raise 'Wrong folder types' unless sources.drop(1).map { |row| row[:folder_kind] } == %w[dvd_video bluray_3d]
  raise 'Wrong 3D path' unless RipStation::DiscFolders.index(sources.last[:source], 'bluray_3d').casecmp?(index)
  puts 'Windows mixed ISO, Blu-ray and DVD selection passed.'
  image = windows.mount_iso(path)
  letter = image.fetch(:letter)
  source = image.fetch(:path)
  begin
    raise 'Unexpected existing attachment' unless image[:created]
    raise 'Wrong ISO contents' unless File.binread("#{letter}:/TEST.TXT") == content
    raise 'Virtual drive not detected' unless windows.mounted_drives.include?(letter)
    raise 'Wrong source path' unless windows.iso_image(letter)[:path].casecmp?(source)
    # Read a real optical volume handle without dd, including a non-zero
    # source and destination offset in the second section.
    disc = { kind: 'cd', label: 'Reader test', source: "\\\\.\\#{letter}:", size: File.size(path), mounted: true }
    cfg = RipStation::DEFAULTS.merge('paths' => { 'cd' => output })
    reader = RipStation::Task.new({}, disc, cfg, -> { false }, ->(line) { puts line }, same_disc: -> { true }) { |_| }
    reader.define_singleton_method(:network_destination?) { true }
    reader.define_singleton_method(:network_image) { |target, size| super(target, size, chunk: 512 * 1024) }
    copy = reader.run
    raise 'Windows Reader mounted ISO mismatch' unless File.binread(path) == File.binread(copy.fetch(:path))
    puts 'Windows Reader mounted ISO and checkpoint comparison passed.'
    raise 'Existing mount claimed by station' if windows.mount_iso(path)[:created]
    begin
      windows.unmount_iso(letter, source.sub('Example', 'Other'))
      raise 'Ejected a different image'
    rescue RipStation::Problem
      raise 'Lost original attachment' unless windows.drive_present?(letter)
    end
  ensure
    windows.unmount_iso(letter, source) if image[:created] && windows.drive_present?(letter)
  end

  # Windows may retain the file handle for a short time after dismount.
  # Only clean up a successful run. On failure report the original error
  # instead of masking it with a second exception from File.unlink.
  50.times do
    break unless windows.drive_present?(letter)
    sleep 0.2
  end
  raise 'Windows still reports the ISO drive after eject' if windows.drive_present?(letter)
  raise 'Source was modified' unless File.size(path) == 1_048_576
  attempts = 0
  begin
    FileUtils.remove_entry(dir)
  rescue Errno::EACCES
    raise if (attempts += 1) >= 50
    sleep 0.2
    retry
  end
  puts 'Windows ISO mount, inspection, duplicate selection and safe eject passed.'
end

if $PROGRAM_NAME == __FILE__
  begin
    test_windows_iso
  rescue StandardError => e
    error = e
    while error
      line = error.backtrace.find { |frame| frame.include?('windows_iso.rb:') }
      puts "::error::Windows ISO test failed at #{line} - #{error.message}"
      error = error.cause
    end
    raise
  end
end
