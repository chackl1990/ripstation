# frozen_string_literal: true

require_relative 'sparse_pgs'

module VideoDiscFixture
  module_function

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
    RipStation::Video2D::MODES.map do |mode|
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
    worker = RipStation::Task.new(tools, disc, cfg, -> { false }, ->(msg) { warn msg if msg.start_with?('Failed') }) do |data|
      titles ||= data[:stereo_titles]
    end
    video = worker.video_info(root, ['-i', source]).fetch('streams').first
    start = (Float(video.fetch('start_time')) * RipStation::BlurayIndex::CLOCK).round
    playlist(root, 1, ['00001'], start: start, seconds: 14)
    playlist(root, 2, ['00000'], start: start, seconds: 28, chapters: [0, 7, 21])
    playlist(root, 3, ['00000'], start: start, seconds: 14)
    result = worker.run
    files = Dir.children(result.fetch(:path)).sort
    unless result[:video_errors] && files == %w[Sample_t00.mkv Sample_t01.incomplete.mkv Sample_t02.mkv] &&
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
