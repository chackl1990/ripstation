# frozen_string_literal: true

require_relative 'audio_wave'
require_relative 'music_brainz'

module RipStation
  class AudioPass
    attr_reader :sheet, :wave, :log, :layout, :signature, :ar, :speed, :errors, :first_sector, :music_id

    # CUETools writes the CUE before streaming the WAV. Use it for display
    # only. The finished pass still validates the sheet, WAV and log together.
    def self.preview_sheet(dir, files)
      cues = files.grep(/\.cue\z/i)
      return unless cues.one?
      CueSheet.new(File.read(File.join(dir, cues.first), encoding: 'bom|utf-8'))
    rescue SystemCallError, ArgumentError, EncodingError, Problem
      nil # The CUE may still be locked or incomplete.
    end

    def initialize(dir, text)
      result = text.match(/Results\s*:\s*([\d.,]+)x;\s*(\d+) errors;/i)
      raise Problem, 'CUETools did not complete the extraction' unless result && !text.match?(/^Error:/i)
      @speed = result[1].tr(',', '.') + '×'
      @errors = result[2].to_i
      cues = Dir.children(dir).grep(/\.cue\z/i)
      raise Problem, 'CUETools did not report an error-free extraction or a usable WAV' unless cues.one?
      cue = File.join(dir, cues.first)
      log_path = cue.sub(/\.cue\z/i, '.log')
      raise Problem, 'Missing CUETools log' unless File.file?(log_path)
      @log = File.read(log_path, encoding: 'bom|utf-8').scrub
      @wave = AudioWave.new(cue.sub(/\.cue\z/i, '.wav'))
      contents = File.read(cue, encoding: 'bom|utf-8')
      @sheet = CueSheet.new(contents)
      sectors = @wave.bytes / AudioWave::SECTOR
      raise Problem, 'WAV ends before the last track' if @sheet.tracks.last[:frame] >= sectors
      @layout = disc_layout(sectors)
      # On an audio-only first session the WAV includes the pregap at
      # sector zero. Keep it in track 1 without shifting later boundaries.
      if @first_sector.zero? && @sheet.first_index.positive?
        @sheet.tracks.drop(1).each { |track| track[:frame] += @sheet.first_index }
      end
      @signature = [@layout, @wave.bytes, @sheet.first_index, @sheet.tracks.map { |t| t.values_at(:number, :frame) },
                    contents[/^REM ACCURATERIPID\s+(\S+)/, 1], @log[/^Read offset correction\s*:\s*(-?\d+)/, 1]]
      @ar = accurate_rip
    end

    private

    # CUERipper lists data tracks in its TOC but omits them from the CUE.
    # CTDB needs the original layout, including the negative data markers.
    def disc_layout(sectors)
      rows = @log.scan(/^[ \t]*(\d+)\s*\|[^|\r\n]+\|[^|\r\n]+\|\s*(\d+)\s*\|\s*(\d+)[ \t]*\r?$/)
                 .map { |values| values.map(&:to_i) }
      numbers = @sheet.tracks.map { |track| track[:number].to_i }
      if rows.empty?
        @first_sector = numbers.first == 1 ? 0 : @sheet.first_index
        return unless numbers == (1..numbers.size).to_a
        starts = @sheet.tracks.map { |t| t[:frame] + @sheet.first_index }
        raise Problem, 'Invalid CD track layout' unless starts.last < sectors && starts.size <= 99
        @music_id = MusicBrainz.disc_id(starts, sectors)
        return (starts << sectors).join(':')
      end
      audio = rows.select { |number, _, _| numbers.include?(number) }
      @first_sector = numbers.first == 1 ? 0 : audio.first&.at(1)
      unless rows.length <= 99 && rows.map(&:first) == (1..rows.size).to_a && audio.map(&:first) == numbers &&
             audio.map { |r| r[1] } == @sheet.tracks.map { |t| t[:frame] + @sheet.first_index } &&
             audio.last[2] + 1 - @first_sector == sectors && rows.all? { |_, start, last| start <= last && last < 500_000 } &&
             rows.each_cons(2).all? { |a, b| a[2] < b[1] }
        raise Problem, 'CUETools track layout and WAV do not agree'
      end
      # MusicBrainz includes leading data tracks but stops at the audio lead-out.
      @music_id = MusicBrainz.disc_id(rows.take(numbers.last).map { |r| r[1] }, audio.last[2] + 1)
      starts = rows.map { |number, start, _| numbers.include?(number) ? start.to_s : "-#{start}" }
      (starts << rows.last[2] + 1).join(':')
    end

    def accurate_rip
      return 'Not found' if @log.match?(/^\[AccurateRip ID: [^\]]+\] disk not present in database/i)
      return 'Unavailable' unless @log.match?(/^\[AccurateRip ID: [^\]]+\] found\./i)
      # Use only the normal-offset CRC/V2 table. A successful lookup or
      # individual track matches at different offsets do not verify a disc.
      tracks = @log.scan(/^[ \t]*(\d+)\s+\[[0-9a-f]{8}\|[0-9a-f]{8}\]\s+\( *\d+\+ *\d+\/ *\d+\)\s+Accurately ripped[ \t]*\r?$/i)
      tracks.flatten.map(&:to_i) == (1..@sheet.tracks.size).to_a ? 'Verified' : 'No match'
    end
  end
end
