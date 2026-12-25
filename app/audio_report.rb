# frozen_string_literal: true

module RipStation
  # The text file and the dashboard use the same section titles and facts.
  class AudioReport
    FILE = 'AudioRipCorrectionReport.txt'
    attr_reader :logs

    def initialize(drive, always, model = nil)
      @logs = []
      @sections = []
      @summary = 'Reading CD'
      @album = { 'Drive' => "#{drive}:", 'Model' => model, 'Output' => 'Pending',
                 'Mode' => always ? 'Always read multiple times' : 'Repeat if unverified',
                 'Read mode' => always ? 'Burst (C2 off)' : 'Secure' }.compact
    end

    def output=(encoding)
      @album['Output'] = encoding.name
      @album['Encoder settings'] = encoding.description
    end

    def album(sheet, edited: false)
      @album.merge!({ 'Artist' => sheet.artist, 'Album' => sheet.album, 'Audio tracks' => sheet.tracks.size }.compact)
      @album['Album title'] = 'Edited in RipStation' if edited
    end

    def section(title, rows)
      @sections << { title: title, rows: rows.compact.map { |label, value| [label, value.to_s] } }
    end

    def finish(summary, final)
      @summary = summary
      @final = { title: 'Final WAV', rows: final.map { |label, value| [label, value.to_s] } }
    end

    def snapshot
      album = { title: 'Album', rows: @album.map { |label, value| [label, value.to_s] } }
      { summary: @summary, sections: [@final, album, *@sections].compact, logs: @logs.dup }
    end

    def write(dir)
      data = snapshot
      lines = ['RipStation  |  Audio CD report', '=' * 62, data[:summary]]
      data[:sections].each do |section|
        lines += ['', section[:title], '-' * 62]
        section[:rows].each { |label, value| lines << "  #{label.ljust(24)} #{value}" }
      end
      lines += ['', 'How to read this report', '-' * 62,
                'Accepted means Windows accepted the speed command.',
                'Average speed measures extraction, including retries.',
                'The drive may round or ignore a requested speed limit.',
                'Burst disables secure reads and C2 checks in CUETools.',
                'The drive can still correct errors internally.',
                'AccurateRip checks the audio without changing it.',
                'Verified means the audio matched a reference in that service.',
                'A majority vote selects the most frequent value of each bit.',
                'Each sample contains 16 bits from one audio channel.',
                'A difference between reads is not necessarily a read error.',
                'CTDB compares the majority WAV to a separate reference.',
                'Identical reads alone cannot rule out a repeated read error.']
      data[:logs].each_with_index do |log, i|
        lines += ['', '=' * 62, "CUETools extraction log · Read #{i + 1} of #{data[:logs].size}", '-' * 62]
        lines.concat(log.lines(chomp: true))
      end
      File.binwrite(File.join(dir, FILE), "\uFEFF" + lines.join("\r\n") + "\r\n")
    end
  end
end
