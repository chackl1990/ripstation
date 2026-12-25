# frozen_string_literal: true

require_relative 'bluray_index'

module RipStation
  # Read the navigation tables before opening the streams. An episode can
  # span files, and two playlists with the same duration can be different cuts.
  class DiscTitles < BlurayIndex
    Plan = Struct.new(:title, :items, :seconds, :chapters, :languages, :input, :start, :rate, :dv) do
      def segments = items.size
    end

    def initialize(disc, cancel, review: nil)
      @root = disc.fetch(:root)
      @dvd = disc[:kind] == 'dvd_video'
      super(@root, cancel, review: review)
    end

    def plans(min_minutes, excluded, &log)
      seen = {}
      minimum = min_minutes * 60
      names = @dvd ? dvd_names : Dir.children(File.join(@bd, 'PLAYLIST')).grep(/\A\d{5}\.mpls\z/i).sort
      result = names.filter_map do |name|
        raise Cancelled, 'Cancelled by operator' if @cancel.call
        begin
          plan = @dvd ? dvd_plan(name) : bluray_plan(name, minimum)
          next if !plan || plan.seconds < minimum
          key = [plan.items, plan.chapters, plan.languages]
          if seen[key]
            @review&.omit(name, plan.seconds, plan.segments, 'duplicate', "Same as #{seen[key]}")
            log.call("Skipped #{name} · Duplicate of #{seen[key]}")
            next
          end
          seen[key] = name
          if (loop_info = title_loop(plan))
            excluded << loop_info.merge(name: name, state: 'loop', chapters: plan.chapters.size, segments: plan.segments)
            log.call("Skipped #{name} · Loop · #{loop_info[:description]}")
            next
          end
          plan
        rescue Invalid, SystemCallError => e
          excluded << { name: name, state: 'failed', error: e.message }
          log.call("Failed #{name} · #{e.message}")
          nil
        end
      end
      raise Invalid, 'No video title meets the minimum length' if result.empty? && excluded.empty?
      result
    end

    private

    def title_loop(plan)
      if (count = repetitions(plan.items))
        return { repetitions: count, seconds: plan.seconds / count, description: "#{count} identical passes" }
      end

      # Some menus have an opening animation before the repeating clip.
      # Only accept a short prefix. A feature with looping credits must stay.
      return if @dvd || plan.segments < 4 || plan.chapters.size > 1
      repeated = plan.items.last
      count = plan.items.reverse_each.take_while { |item| item == repeated }.size
      return if count < 3 || !(plan.segments - count).between?(1, 2)

      intro = plan.items.take(plan.segments - count)
      first = intro.last
      return if first.first == repeated.first || first[2] != repeated[2]
      if first[3] != repeated[3]
        # A longer first cut (e.g. 75.04 s then 70 x 60.04 s) needs
        # stronger evidence than three repeats or similar timestamps.
        period = repeated[3] - repeated[2]
        opening = first[3] - first[2]
        return unless intro.one? && count >= 10 && plan.chapters.all?(&:zero?)
        return if [period, opening].max > 120 * CLOCK || count * period < 9 * opening
      elsif intro.size == 2
        lead = intro.first
        return if [first.first, repeated.first].include?(lead.first) || lead[3] - lead[2] >= repeated[3] - repeated[2]
      end

      before = intro.map { |item| "#{item.first}.m2ts once" }.join(', ')
      { repetitions: count, seconds: (repeated[3] - repeated[2]).fdiv(CLOCK),
        description: "#{before}, then #{repeated.first}.m2ts #{count} times" }
    end

    def bluray_plan(name, minimum = 0)
      data = metadata('PLAYLIST', name, 'MPLS')
      main = data.int(8)
      primary = data.entries(main + 10, data.short(main + 6))
      raise Invalid, 'Empty playlist' if primary.empty?
      items = primary.map do |item|
        raise Invalid, 'Unsupported Blu-ray play item' unless item.read(0, 9).match?(/\A[0-9]{5}M2TS\z/)
        start, finish = item.read(12, 8).unpack('N2')
        raise Invalid, 'Invalid play interval' unless finish > start
        [item.read(0, 5), nil, start, finish]
      end
      seconds = items.sum { |_, _, a, b| b - a }.fdiv(CLOCK)
      # Short intros can change tracks or angles between clips. They are
      # outside the requested selection and must not count as failed titles.
      if seconds < minimum
        @review&.omit(name, seconds, items.size, 'short', "Minimum length · #{minimum / 60} min")
        return
      end
      raise Invalid, 'Multi-angle playlist' if primary.any? { |item| item.byte(10).anybits?(0x10) }
      languages = playlist_languages(primary)
      chapters = chapter_marks(data, items).map { |tick| tick.fdiv(CLOCK) }
      # libbluray requires a disc with at least one 180 s title. A short
      # single-clip title can be read directly if its first timestamp matches.
      if seconds < 180 && items.one?
        input = ['-f', 'mpegts', '-i', File.join(@bd, 'STREAM', "#{items.first[0]}.m2ts")]
        start = items.first[2].fdiv(CLOCK)
      else
        input = ['-playlist', name.to_i.to_s, '-i', "bluray:#{@root}"]
      end
      rates = primary.filter_map do |item|
        next if item.byte(36).zero?
        attr = 49 + item.byte(48)
        RATES[item.byte(attr + 2) & 15] if item.byte(attr) >= 2
      end.uniq
      # STN table byte 7 counts Dolby Vision enhancement streams.
      dv = primary.any? { |item| item.byte(43).positive? }
      Plan.new(name, items, seconds, chapters, languages, input, start, rates.one? ? rates.first : nil, dv)
    end

    # An intro or credits clip may omit tracks. Require every declared
    # PID in the subsequent FFprobe scan, including those absent at start.
    def playlist_languages(primary)
      formats = {}
      languages = {}
      primary.each do |item|
        each_track(item) do |pid, lang, coding|
          previous = languages[pid]
          if previous && (formats[pid] != coding || (lang != 'und' && previous != 'und' && previous != lang))
            raise Invalid, format('Conflicting track format or language at PID 0x%04x in %s.m2ts', pid, item.read(0, 5))
          end
          formats[pid] = coding
          languages[pid] = lang unless previous && lang == 'und'
        end
      end
      languages
    end

    def ifo(name, magic)
      path = File.join(@root, 'VIDEO_TS', name)
      raise Invalid, 'Invalid IFO size' unless File.size(path).between?(2048, 16_777_216)
      table = Table.new(File.binread(path))
      raise Invalid, 'Invalid DVD navigation table' unless table.read(0, magic.size) == magic
      table
    end

    # VMG title numbers are global. Within a title set the PTT table maps
    # each chapter to a program chain and program, not to a VOB filename.
    def dvd_names
      @vmg = ifo('VIDEO_TS.IFO', 'DVDVIDEO-VMG')
      @titles = @vmg.int(0xc4) * 2048
      count = @vmg.short(@titles)
      raise Invalid, 'Invalid DVD title count' unless count.between?(1, 99)
      (1..count).map { |n| format('DVD title %02d', n) }
    end

    def dvd_plan(name)
      number = name[-2, 2].to_i
      entry = @titles + 8 + (number - 1) * 12
      set, local = @vmg.read(entry + 6, 2).unpack('CC')
      raise Invalid, 'Multi-angle DVD title' if @vmg.byte(entry + 1) > 1
      count = @vmg.short(entry + 2)
      raise Invalid, 'Invalid DVD chapter count' unless count.between?(1, 999)
      vts = ifo(format('VTS_%02d_0.IFO', set), 'DVDVIDEO-VTS')
      ptt = vts.int(0xc8) * 2048
      raise Invalid, 'Invalid DVD title set' unless local.between?(1, vts.short(ptt))
      first = ptt + vts.int(ptt + 8 + (local - 1) * 4)
      parts = Array.new(count) { |i| vts.read(first + 4 * i, 4).unpack('n2') }
      chain = parts.first.first
      raise Invalid, 'Non-linear DVD title' unless parts.all? { |id, _| id == chain }
      pgcit = vts.int(0xcc) * 2048
      raise Invalid, 'Invalid program chain' unless chain.between?(1, vts.short(pgcit))
      pgc = pgcit + vts.int(pgcit + 12 + (chain - 1) * 8)
      programs, cells = vts.read(pgc + 2, 2).unpack('CC')
      mapping = pgc + vts.short(pgc + 230)
      playback = pgc + vts.short(pgc + 232)
      starts = parts.map do |_, program|
        raise Invalid, 'Invalid DVD chapter' unless program.between?(1, programs)
        vts.byte(mapping + program - 1)
      end
      raise Invalid, 'Unsupported DVD cell order' unless starts == starts.uniq.sort && starts.first == 1 && starts.last <= cells
      seconds = 0.0
      chapters = []
      items = Array.new(cells) do |i|
        pos = playback + i * 24
        chapters << seconds if starts.include?(i + 1)
        seconds += dvd_seconds(vts.read(pos + 4, 4))
        [set, vts.int(pos + 8), vts.int(pos + 20)]
      end
      raise Invalid, 'Empty DVD title' unless seconds.positive?
      Plan.new(name, items, seconds, chapters, {}, ['-f', 'dvdvideo', '-title', number.to_s, '-i', @root])
    end

    def dvd_seconds(bytes)
      h, m, s = bytes.bytes.first(3).map { |byte| 10 * (byte >> 4) + (byte & 15) }
      frame = bytes.getbyte(3)
      f = 10 * ((frame & 63) >> 4) + (frame & 15)
      h * 3600 + m * 60 + s + f.fdiv(frame >> 6 == 3 ? 30_000.0 / 1001 : 25)
    end
  end
end
