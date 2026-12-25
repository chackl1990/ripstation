# frozen_string_literal: true

require_relative 'sparse_pgs'

module VideoDiscFixture
  module_function

  # Synthetic movie, three short clips and a menu with and without its intro.
  # No user files or video streams are needed on either CI runner.
  def check_playlist_review
    Dir.mktmpdir('BD titles ') do |dir|
      playlist(dir, 42, ['00111'], start: 0, seconds: 7681.44, chapters: [0, 100, 1000])
      [5, 41, 65].each_with_index do |length, i|
        playlist(dir, i + 1, [format('%05d', i)], start: 0, seconds: length)
      end
      repeated = ['00113'] * 70
      playlist(dir, 4, ['00112'] + repeated, start: 0, seconds: 60.04, overrides: { '00112' => { seconds: 75.04 } })
      playlist(dir, 5, repeated, start: 0, seconds: 60.04)
      cancel = -> { false }
      messages = []
      review = RipStation::PlaylistReview.new(cancel, messages.method(:<<))
      index = RipStation::DiscTitles.new({ kind: 'bluray_uhd', root: dir }, cancel, review: review)
      excluded = []
      plans = index.plans(10, excluded) { |s| messages << s }
      FileUtils.remove_entry(File.join(dir, 'BDMV')) # The second opinion must not read the disc again.
      titles = RipStation::StereoTitles.new(plans, excluded, timing: :copy_2d, review: review)
      rows = titles.snapshot
      raise "Wrong playlist states #{rows}" unless rows.map { |r| r[:state] } == %w[short short short loop loop pending]
      main = rows.select { |r| r[:main_feature] }
      raise "Wrong libbluray result #{messages}" unless main.one? && main.first[:name] == '00042.mpls'
      raise "Wrong duplicate filter #{messages}" unless messages.any? { |s| s.include?('4 of 6 playlists') }
      raise 'Unexpected review' if rows.any? { |r| r[:review] }
      raise 'Wrong selected duration' unless titles.remaining[:seconds] == 7681.44
      true
    end
  end

  def stream_hashes(ffmpeg, path)
    result, status = Open3.capture2(ffmpeg, '-v', 'error', '-i', path, '-map', '0', '-c', 'copy', '-f', 'streamhash', '-')
    # FFmpeg 9 adds a header and reports the byte count for each stream.
    hashes = result.scan(/^(\d+),.*?([0-9a-f]{64})\r?$/i)
    raise 'Missing tracks during reorder' unless status.success? && hashes.map(&:first) == %w[0 1 2 3 4 5 6 7]
    hashes
  end

  def playlist(root, id, clips, start:, seconds:, chapters: [0], languages: {}, overrides: {})
    clock = RipStation::BlurayIndex::CLOCK
    body = [0, clips.size, 0].pack('n3')
    clips.each do |clip|
      options = overrides.fetch(clip, {})
      tracks = options.fetch(:languages, languages)
      first = options.fetch(:start, start)
      item = "\0".b * 48
      item[0, 9] = "#{clip}M2TS"
      item[12, 8] = [first, first + (options.fetch(:seconds, seconds) * clock).round].pack('N2')
      item[36, 3] = [1, tracks.keys.count { |pid| pid < 0x1200 }, tracks.keys.count { |pid| pid >= 0x1200 }].pack('C3')
      item << [3, 1, 0x1011, 2, 0x1b, 0x62].pack('CCnCCC')
      tracks.each do |pid, lang|
        item << [3, 1, pid].pack('CCn')
        item << (pid < 0x1200 ? [5, options.fetch(:audio_codec, 0x81), 0x31].pack('C3') : [4, 0x90].pack('C2')) << lang
      end
      body << [item.bytesize].pack('n') << item
    end
    marks = [chapters.size].pack('n')
    chapters.each { |s| marks << [1, 0, start + s * clock, 0xffff, 0].pack('nnNnN') }
    header = ['MPLS0200', 64, 68 + body.bytesize].pack('a8N2').ljust(64, "\0")
    dir = File.join(root, 'BDMV', 'PLAYLIST')
    FileUtils.mkdir_p(dir)
    File.binwrite(File.join(dir, format('%05d.mpls', id)), header + [body.size].pack('N') + body + [marks.size].pack('N') + marks)
  end

  def check_direct(tools, root)
    stream = File.join(root, 'BDMV', 'STREAM', '00000.m2ts')
    FileUtils.mkdir_p(File.dirname(stream))
    File.binwrite(File.join(root, 'BDMV', 'index.bdmv'), 'INDX0200')
    system(tools[:ffmpeg], '-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=size=320x180:rate=24:duration=12',
           '-f', 'lavfi', '-i', 'anullsrc=r=48000:d=12', '-c:v', 'libx264', '-preset', 'ultrafast',
           '-g', '24', '-c:a', 'ac3', '-f', 'mpegts', '-mpegts_m2ts_mode', '1', stream, exception: true)
    disc = { kind: 'bluray_video', folder: root, root: root, label: 'Sample', letter: 'Folder1' }
    cfg = RipStation::DEFAULTS.merge('paths' => { 'bluray_video_mkv' => root }, 'min_minutes' => 0,
                                     'video_formats' => { 'bluray_video' => 'mkvmerge' })
    log = []
    worker = RipStation::Task.new(tools, disc, cfg, -> { false }, ->(msg) { log << msg }) { |_| }
    video = worker.video_info(root, ['-i', stream]).fetch('streams').first
    worker.define_singleton_method(:execute) do |argv, *args, **opts, &block|
      if argv.first == tools[:ffprobe] && !argv.last.end_with?('.mkv')
        raise "Unexpected FFprobe input #{argv.last}"
      end
      super(argv, *args, **opts, &block)
    end
    start = (Float(video.fetch('start_time')) * RipStation::BlurayIndex::CLOCK).round
    playlist(root, 1, ['00000'], start: start, seconds: 12, chapters: [0, 6], languages: { 0x1100 => 'eng' })
    result = worker.run
    text = File.read(File.join(result.fetch(:path), 'VideoRipVerificationReport.txt'), encoding: 'UTF-8')
    unless result[:video_report].lines.map(&:chomp) == text.lines.map(&:chomp) && text.include?('Sample_t00.mkv') &&
           text.include?('ac3') && text.include?('Chapters  2') && log.include?('MKVToolNix Direct · 00001.mpls')
      raise "Direct mux verification failed #{text}"
    end
    result
  end

  def run(tools, root, sample)
    stream = File.join(root, 'BDMV', 'STREAM', '00000.m2ts')
    FileUtils.mkdir_p(File.dirname(stream))
    FileUtils.copy_file(sample, stream)
    disc = { kind: 'bluray_video', folder: root, root: root, label: 'Sample', letter: 'Folder1' }
    cfg = RipStation::DEFAULTS.merge('paths' => { 'bluray_video_mkv' => root }, 'min_minutes' => 0)
    task = RipStation::Task.new(tools, disc, cfg, -> { false }, ->(_) {})
    video = task.video_info(root, ['-i', stream]).fetch('streams').first
    start = (Float(video.fetch('start_time')) * RipStation::BlurayIndex::CLOCK).round
    playlist(root, 1, ['00000'], start: start, seconds: 3, chapters: [0, 2], languages: SparsePGS::LANGUAGES)
    %w[ffmpeg_copy ffmpeg_encode].map do |mode|
      opts = cfg.merge('video_formats' => { 'bluray_video' => mode }, 'video2d_test' => mode == 'ffmpeg_encode')
      worker = RipStation::Task.new(tools, disc, opts, -> { false }, ->(msg) { warn msg if msg.start_with?('Failed') }) { |_| }
      result = worker.run
      file = mode == 'ffmpeg_copy' ? File.join(result[:path], 'Sample_t00.mkv') : result[:path]
      info = worker.video_info(root, ['-i', file])
      raise 'Missing 2D tracks' unless info['streams'].map { |s| s['codec_name'] } == ['h264', *(['ac3'] * 4), *(['hdmv_pgs_subtitle'] * 3)]
      raise 'Missing 2D chapters' unless info['chapters'].size == 2
      raise 'Missing 2D languages' unless info['streams'].drop(1).map { |s| s.dig('tags', 'language') } == SparsePGS::LANGUAGES.values
      if mode == 'ffmpeg_copy'
        hashes = [sample, file].map do |path|
          hash, status = Open3.capture2(tools[:ffmpeg], '-v', 'error', '-i', path, '-map', '0:v:0', '-f', 'hash', '-')
          raise 'Failed to decode lossless video' unless status.success? && hash.start_with?('SHA256=')
          hash
        end
        raise 'Lossless copy changed video frames' unless hashes.uniq.one?
      end
      file
    end
  end

  # A real FFmpeg byte reader sees a continuity error at a block boundary.
  # Only the second retry sees the correct input. Verify the entire pipe.
  def check_packet_retry(ffmpeg, root)
    block = RipStation::VideoReader::BLOCK
    clean = ''.b
    (block * 6 / 192).times do |n|
      clean << [n, 0x47, 0x10, 0x11, 0x10 | (n % 16)].pack('NC4') << ('a' * 184)
    end
    bad = clean.dup
    bad.setbyte(3 * block + 7, 0x19)
    wrong = clean.dup
    wrong.setbyte(2 * block - 100, 1)
    paths = [bad, wrong, clean].map.with_index do |bytes, i|
      path = File.join(root, "region#{i}.bin")
      File.binwrite(path, bytes)
      path
    end
    [true, false].each do |success|
      offsets = []
      speeds = []
      reader = RipStation::VideoReader.new(ffmpeg, ['-i', paths.first], clean.size, ->(_) {},
                                          RipStation::JobLog.new, -> { 1 }, -> { true },
                                          pids: [0x1011], speed: ->(v) { speeds << v })
      reader.define_singleton_method(:command) do |offset|
        offsets << offset
        args = super(offset)
        args[args.index('-i') + 1] = paths[1] if offsets.size == 2
        args[args.index('-i') + 1] = paths[2] if success && offsets.size == 3
        args
      end
      input, output = IO.pipe
      reader.start(output)
      received = input.binmode.read
      input.close
      reader.stop
      raise 'Unexpected retry output' unless !reader.failed && received == (success ? clean : bad)
      tries = success ? 2 : 10
      raise "Wrong retry range #{offsets}" unless offsets == [0] + [2 * block - 6144] * tries
      raise "Speed not restored #{speeds}" unless speeds == [true, false]
      events = reader.window.events
      raise "Wrong report #{events}" unless events.size == 2 && events.all? { |e| e.last(2) == [tries, success] }
    end
    true
  end

  # Probe a full title but end just the first reader mid-packet, with
  # exit code zero. Compare every saved track against an uninterrupted rip.
  def check_resume(tools, root)
    stream = File.join(root, 'BDMV', 'STREAM', '00000.m2ts')
    FileUtils.mkdir_p(File.dirname(stream))
    SparsePGS.build(tools[:ffmpeg], stream, seconds: 24, size: '160x96')
    cut = RipStation::VideoReader::BLOCK * 3 + 123
    partial = File.join(root, 'short.bin')
    File.binwrite(partial, File.binread(stream, cut))
    raise 'Test title too short' unless File.size(stream) > cut
    disc = { kind: 'bluray_video', folder: root, root: root, label: 'Sample', letter: 'Folder1' }
    cfg = RipStation::DEFAULTS.merge('paths' => { 'bluray_video_mkv' => root }, 'min_minutes' => 0,
                                     'video_formats' => { 'bluray_video' => 'ffmpeg_copy' })
    original = RipStation::Task.new(tools, disc, cfg.merge('retries' => 0), -> { false }, ->(_) {}) { |_| }
    video = original.video_info(root, ['-i', stream]).fetch('streams').first
    start = (Float(video.fetch('start_time')) * RipStation::BlurayIndex::CLOCK).round
    playlist(root, 1, ['00000'], start: start, seconds: 24, chapters: [0, 12], languages: SparsePGS::LANGUAGES)
    reference = Dir[File.join(original.run[:path], '*.mkv')].fetch(0)
    [:resume, :preroll, :mismatch, :persistent, :removed].each do |scenario|
      offsets = []
      log = []
      worker = RipStation::Task.new(tools, disc, cfg, -> { false }, ->(msg) { log << msg },
                                    same_disc: -> { scenario != :removed }) { |_| }
      worker.define_singleton_method(:video_reader) do |plan, layout|
        reader = super(plan, layout)
        def reader.wait_before_retry = nil
        reader.define_singleton_method(:command) do |offset|
          offsets << offset
          args = super(offset)
          args[args.index('-i') + 1] = partial if offsets.one? || scenario == :persistent
          # A Blu-ray reader can seek to an earlier access point. A
          # seek past the boundary must never be treated as a match.
          if offset.positive?
            args[args.index('-skip_initial_bytes') + 1] = (offset - 24_384).to_s if scenario == :preroll
            args[args.index('-skip_initial_bytes') + 1] = (offset + 192).to_s if scenario == :mismatch
          end
          args
        end
        reader
      end
      result = worker.run
      expected = scenario == :removed ? [0] : [0, RipStation::VideoReader::BLOCK * 2]
      raise "Unexpected seeks #{offsets}" unless offsets == expected
      file = Dir[File.join(result[:path], '*.mkv')].fetch(0)
      unless %i[resume preroll].include?(scenario)
        raise "Unsafe resume #{scenario} #{log}" unless result[:video_incomplete] && file.end_with?('.incomplete.mkv')
        next
      end
      raise "Retry failed #{log}" if result[:video_errors] || !log.any? { |s| s.include?("Resuming at byte #{cut}") }
      signatures = [reference, file].map do |path|
        stamps, status = Open3.capture2(tools[:ffprobe], '-v', 'error', '-show_entries',
                                      'packet=stream_index,pts,dts,duration', '-of', 'csv', path)
        raise 'Failed to inspect packets' unless status.success? && !stamps.empty?
        [stream_hashes(tools[:ffmpeg], path), stamps]
      end
      raise 'Retry changed content or timestamps' unless signatures.uniq.one?
    end
  end

  # Create a real continuity error in a video PES, then simulate early EOF
  # on a separate playlist. Run both through the normal publishing path.
  def check_recovery(tools, root)
    dir = File.join(root, 'BDMV', 'STREAM')
    FileUtils.mkdir_p(dir)
    source = File.join(dir, '00000.m2ts')
    system(tools[:ffmpeg], '-v', 'error', '-f', 'lavfi', '-i', 'testsrc2=size=128x96:rate=24:duration=14',
           '-f', 'lavfi', '-i', 'anullsrc=r=48000:d=14', '-c:v', 'libx264', '-preset', 'ultrafast',
           '-g', '24', '-c:a', 'ac3', '-f', 'mpegts', '-mpegts_m2ts_mode', '1', source, exception: true)
    damaged = File.binread(source)
    offset = (damaged.size * 2 / 3 / 192 * 192).step(damaged.size, 192).find do |i|
      damaged.byteslice(i + 4, 3) == "\x47\x10\x11".b
    end
    raise 'Cannot find a video packet' unless offset
    damaged.slice!(offset, 192)
    File.binwrite(File.join(dir, '00001.m2ts'), damaged)
    disc = { kind: 'bluray_video', folder: root, root: root, label: 'Sample', letter: 'Folder1' }
    cfg = RipStation::DEFAULTS.merge('paths' => { 'bluray_video_mkv' => root }, 'min_minutes' => 0,
                                     'video_formats' => { 'bluray_video' => 'ffmpeg_copy' })
    titles = nil
    job_log = RipStation::JobLog.new(root, 'Z-' + 'b' * 24)
    worker = RipStation::Task.new(tools, disc, cfg, -> { false }, ->(msg) { warn msg if msg.start_with?('Failed') },
                                  job_log: job_log) do |data|
      titles ||= data[:stereo_titles]
    end
    video = worker.video_info(root, ['-i', source]).fetch('streams').first
    start = (Float(video.fetch('start_time')) * RipStation::BlurayIndex::CLOCK).round
    playlist(root, 1, ['00001'], start: start, seconds: 14)
    playlist(root, 2, ['00000'], start: start, seconds: 28, chapters: [0, 7, 21])
    playlist(root, 3, ['00000'], start: start, seconds: 14)
    result = worker.run
    report = File.read(File.join(root, "job-#{job_log.id}.txt"), encoding: 'UTF-8').split('Packet recovery report').last
    raise 'Incomplete packet report' unless report.include?('10/10 rereads') && report.include?('Discarded by FFmpeg')
    files = Dir.children(result.fetch(:path)).sort
    unless result[:video_errors] && result[:video_incomplete] && titles.snapshot.map { |t| t[:incomplete] } == [nil, true, nil] &&
           files == %w[Sample_t00.mkv Sample_t01.incomplete.mkv Sample_t02.mkv VideoRipVerificationReport.txt] &&
           titles.snapshot.map { |row| row[:state] } == %w[damaged damaged completed] &&
           result[:message].include?('First error in stream 0') && result[:percent].between?(74, 76)
      raise "Unexpected recovery result: #{result} · #{files} · #{titles.snapshot}"
    end
    result
  end

  # Exercise the actual FFmpeg sector split on both Linux and Windows.
  # The first clip is deliberately shorter and has a higher clip number.
  def check_staging(tools, root)
    bd = File.join(root, 'BDMV')
    stream = File.join(bd, 'STREAM')
    FileUtils.mkdir_p(stream)
    File.binwrite(File.join(bd, 'index.bdmv'), 'INDX0300')
    clips = { '00300' => 'A' * (37 * 6144), '00000' => 'B' * (122 * 6144) }
    clips.each { |id, data| File.binwrite(File.join(stream, "#{id}.m2ts"), data) }
    playlist(root, 0, clips.keys, start: 0, seconds: 100)
    input = File.join(root, 'sample.bin')
    File.binwrite(input, clips.values.join)
    disc = { root: root, kind: 'bluray_uhd' }
    plan = RipStation::DiscTitles.new(disc, -> { false }).plans(0, []) { |_| }.first
    plan.input = ['-i', input]
    task = RipStation::Task.new(tools, disc, RipStation::DEFAULTS, -> { false }, ->(_) {})
    Dir.mktmpdir('DV-', root) do |work|
      staged = task.stage_dolby_playlist(work, plan, ->(*) {})
      raise 'Playlist changed' unless FileUtils.compare_file(staged, File.join(bd, 'PLAYLIST', plan.title))
      clips.each do |id, data|
        file = File.join(work, 'BDMV', 'STREAM', "#{id}.m2ts")
        raise "Incorrect boundary at #{id}" unless File.binread(file) == data
      end
    end
    plan
  end
end
