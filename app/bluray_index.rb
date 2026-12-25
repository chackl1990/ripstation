# frozen_string_literal: true

require_relative 'playlist_review'

module RipStation
  # Only metadata is read here. Resolve both views and their exclusive packet
  # limits before any M2TS stream is opened. Blu-ray times use a 45 kHz clock.
  class BlurayIndex
    CLOCK = 45_000
    PACKET = 192
    RATES = { 1 => [24_000, 1001], 2 => [24, 1], 3 => [25, 1], 4 => [30_000, 1001],
              6 => [50, 1], 7 => [60_000, 1001] }.freeze
    Clip = Struct.new(:path, :pid, :bytes)
    Plan = Struct.new(:title, :swap, :fps, :pairs, :seconds, :chapters, :languages, :timeline, :view_size) do
      def segments = pairs.size
      def frames = (seconds * fps.first / fps.last).round
      def bytes = pairs.sum { |pair| pair.sum(&:bytes) }
    end
    Invalid = Class.new(Problem)

    # Length-prefixed structures in MPLS and CLPI use big-endian integers.
    class Table
      def initialize(data)
        @data = data
      end

      def read(offset, size)
        value = @data.byteslice(offset, size)
        raise Invalid, 'Truncated Blu-ray metadata' unless value&.bytesize == size
        value
      end

      def byte(offset) = read(offset, 1).getbyte(0)
      def short(offset) = read(offset, 2).unpack1('n')
      def int(offset) = read(offset, 4).unpack1('N')

      def entries(offset, count, wide: false)
        Array.new(count) do
          length = wide ? int(offset) : short(offset)
          offset += wide ? 4 : 2
          object = Table.new(read(offset, length))
          offset += length
          object
        end
      end

      def extension(major, minor)
        pos = int(read(0, 4) == 'MPLS' ? 16 : 24)
        return if pos.zero?
        byte(pos + 11).times do |i|
          entry = pos + 12 + i * 12
          return pos + int(entry + 4) if short(entry) == major && short(entry + 2) == minor
        end
        nil
      end
    end

    def initialize(root, cancel, review: nil)
      @bd = File.join(root, 'BDMV')
      @cancel = cancel
      @review = review
    end

    # A title is an ordered set of paired play items, not an individual
    # stream or a running time. Keep localized cuts and alternate chapters.
    def full_plans(min_minutes, excluded: [], &warning)
      seen = {}
      plans = []
      Dir.children(File.join(@bd, 'PLAYLIST')).grep(/\A\d{5}\.mpls\z/i).sort.each do |name|
        raise Cancelled, 'Cancelled by operator' if @cancel.call
        summary = nil
        begin
          title = playlist(name, min_minutes * 60 * CLOCK)
          next unless title
          key = title.except(:name)
          if seen[key]
            @review&.omit(name, title[:duration].fdiv(CLOCK), title[:items].size, 'duplicate', "Same as #{seen[key]}")
            next
          end
          seen[key] = name
          summary = { name: name, seconds: title[:duration].fdiv(CLOCK), chapters: title[:chapters].size,
                      segments: title[:items].size }
          if (count = repetitions(title[:items]))
            excluded << summary.merge(state: 'loop', repetitions: count)
            warning&.call("Skipped #{name} · Loop · #{count} identical passes through the same clip pairs and cuts")
            next
          end
          timeline = []
          pairs = title[:items].map do |base, other, start, finish|
            left, first = full_clip(base, 0x1011, start, finish)
            right, second = full_clip(other, 0x1012, start, finish)
            raise Invalid, '3D views have different start times' if (first - second).abs > 256
            timeline << [start, finish, first]
            [left, right]
          end
          plans << Plan.new(name, title[:swap], title[:fps], pairs, title[:duration].fdiv(CLOCK),
                               title[:chapters], title[:languages], timeline, title[:view_size])
        rescue Invalid, SystemCallError => e
          # Once an MVC playlist qualifies, missing or broken clips are a
          # title failure. Unsupported playlist layouts remain simple skips.
          if summary || e.is_a?(SystemCallError)
            excluded << (summary || { name: name }).merge(state: 'failed', error: e.message)
            warning&.call("Failed #{name} · #{e.message}")
          else
            warning&.call("Skipped #{name} · #{e.message}")
          end
        end
      end
      raise Invalid, 'No supported MVC playlist meets the minimum title length' if plans.empty? && excluded.empty?
      plans
    end

    def plan(minutes = 10, &warning)
      raise Invalid, 'Invalid 3D test duration' unless minutes.is_a?(Integer) && minutes.between?(1, 240)
      limit = minutes * 60 * CLOCK
      titles = Dir.children(File.join(@bd, 'PLAYLIST')).grep(/\A\d{5}\.mpls\z/i).sort
      best = nil
      titles.each do |name|
        raise Cancelled, 'Cancelled by operator' if @cancel.call
        begin
          candidate = playlist(name, limit)
          if candidate && (count = repetitions(candidate[:items]))
            warning&.call("Skipped #{name} · Loop · #{count} identical passes through the same clip pairs and cuts")
            next
          end
          best = candidate if candidate && (!best || candidate[:duration] > best[:duration])
        rescue Invalid, SystemCallError
          next # A broken bonus playlist need not hide a valid main title.
        end
      end
      raise Invalid, "No readable MVC playlist of at least #{minutes} min. Test stopped." unless best
      remaining = limit
      timeline = []
      pairs = []
      best[:items].each do |base, other, start, finish|
        break if remaining.zero?
        ticks = [remaining, finish - start].min
        a, b = [base, other].map { |id| clip(id, start, ticks, id == base ? 0x1011 : 0x1012) }
        raise Invalid, '3D views have different cut points' if (a.last - b.last).abs > 256
        pairs << [a.first, b.first]
        # Budget the entire requested play item. Rounding in the CPI of
        # one eye must never buy even one extra packet in a later clip.
        remaining -= ticks
        duration = [a.last, b.last, ticks].min
        duration = ticks if remaining.positive? && ticks - duration <= 256
        timeline << [start, start + duration, start]
        # The last cut must be on an indexed random access boundary.
        # Never compensate for rounding by reading the following section.
        raise Invalid, 'Cannot safely join trimmed Blu-ray clips' if remaining.positive? && duration < ticks
      end
      ticks = timeline.sum { |start, finish, _| finish - start }
      raise Invalid, 'Missing safe test cut point' unless (limit - ticks).between?(0, 2 * CLOCK)
      marks = best[:chapters].take_while { |tick| tick < ticks }
      Plan.new(best[:name], best[:swap], best[:fps], pairs, ticks.fdiv(CLOCK), marks, best[:languages], timeline, best[:view_size])
    end

    private

    # Require three complete, identical cycles covering the entire playlist.
    # Items include both eye IDs and both cut times. A recurring intro, a
    # different ending or regularly spaced chapters alone never qualifies.
    def repetitions(items)
      1.upto(items.size / 3) do |period|
        next unless (items.size % period).zero?
        return items.size / period if (period...items.size).all? { |i| items[i] == items[i % period] }
      end
      nil
    end

    def metadata(folder, name, magic)
      path = File.join(@bd, folder, name)
      size = File.size(path)
      raise Invalid, 'Invalid Blu-ray metadata size' unless size.between?(32, 8_388_608)
      data = File.binread(path, size)
      table = Table.new(data)
      raise Invalid, 'Invalid Blu-ray metadata' unless table.read(0, 4) == magic
      @review&.capture(name, data) if magic == 'MPLS'
      table
    end

    def playlist(name, minimum)
      data = metadata('PLAYLIST', name, 'MPLS')
      ext = data.extension(2, 2) # SubPath extension, type 8 = MVC dependent view.
      return unless ext
      path = data.entries(ext + 6, data.short(ext + 4), wide: true).find { |sub| sub.byte(1) == 8 }
      return unless path
      main = data.int(8)
      primary = data.entries(main + 10, data.short(main + 6))
      secondary = path.entries(6, path.byte(5))
      raise Invalid, 'Unpaired 3D play items' if primary.empty? || primary.size != secondary.size
      fps = view_size = nil
      items = primary.zip(secondary).map.with_index do |(a, b), index|
        return unless [a, b].all? { |item| item.read(0, 9).match?(/\A[0-9]{5}M2TS\z/) }
        return if a.read(0, 5) == b.read(0, 5)
        raise Invalid, 'Multi-angle or multi-clip 3D play item' if a.byte(10).anybits?(0x10) || b.byte(12).odd?
        start, finish = a.read(12, 8).unpack('N2')
        return unless finish > start && b.short(22) == index && b.read(14, 8) == a.read(12, 8)
        # First primary video entry in the STN table, then stream attributes.
        attr = 49 + a.byte(48)
        format = a.byte(attr + 2)
        rate = RATES[format & 15]
        # Nominal MVC view size for the early hardware check. FFprobe
        # still determines the actual dimensions used for verification.
        view_size ||= (format >> 4) == 5 ? [1280, 720] : [1920, 1080]
        return unless a.byte(attr + 1) == 0x1b && rate && (!fps || fps == rate)
        fps = rate
        [a.read(0, 5), b.read(0, 5), start, finish]
      end
      duration = items.sum { |_, _, start, finish| finish - start }
      if duration < minimum
        @review&.omit(name, duration.fdiv(CLOCK), items.size, 'short', "Minimum length · #{minimum / CLOCK / 60} min")
        return
      end
      languages = primary.map { |item| stream_languages(item) }
      raise Invalid, 'Track layout changes within this playlist' unless languages.uniq.one?
      { name: name, swap: data.byte(56).anybits?(0x10), fps: fps, items: items, duration: duration,
        chapters: chapter_marks(data, items), languages: languages.first, view_size: view_size }
    end

    # Entry marks point into individual clips. Translate to the playlist
    # clock before writing chapter boundaries, including seamless joins.
    def chapter_marks(data, items)
      pos = data.int(12)
      return [] if pos.zero?
      offset = 0
      starts = items.map do |_, _, start, finish|
        here = offset
        offset += finish - start
        here
      end
      data.short(pos + 4).times.filter_map do |i|
        mark = pos + 6 + i * 14
        next unless data.byte(mark + 1) == 1
        index = data.short(mark + 2)
        raise Invalid, 'Invalid chapter reference' unless items[index]
        start, finish = items[index].last(2)
        time = data.int(mark + 4)
        next unless time.between?(start, finish)
        tick = starts[index] + time - start
        tick if tick < offset
      end.uniq.sort
    end

    # MPEG-TS often omits languages that are present in the MPLS STN table.
    def stream_languages(item)
      result = {}
      each_track(item) { |pid, lang, _| result[pid] = lang }
      result
    end

    def each_track(item)
      pos = 48
      item.read(36, 3).bytes.each_with_index do |count, group|
        count.times do
          entry = item.read(pos + 1, item.byte(pos))
          pos += entry.size + 1
          attr = item.read(pos + 1, item.byte(pos))
          pos += attr.size + 1
          next if group.zero?
          next if group == 2 && attr.getbyte(0) != 0x90
          raise Invalid, 'Unsupported external track' unless entry.getbyte(0) == 1 && entry.size >= 3
          pid = entry.unpack1('@1n')
          # Audio carries both a coding type and a format/sample-rate byte.
          prefix = group == 1 ? 2 : 1
          lang = attr.byteslice(prefix, 3)
          yield pid, lang&.match?(/\A[a-z]{3}\z/i) ? lang.downcase : 'und', attr.byteslice(0, prefix)
        end
      end
    end

    def full_clip(id, pid, start, finish)
      table = metadata('CLIPINF', "#{id}.clpi", 'HDMV')
      stream = File.join(@bd, 'STREAM', "#{id}.m2ts")
      bytes = table.int(56) * PACKET
      raise Invalid, 'Inconsistent 3D stream size' unless bytes.positive? && bytes == File.size(stream)
      sequence = table.int(8)
      first, last = table.read(sequence + 18, 8).unpack('N2')
      unless table.byte(sequence + 5) == 1 && table.byte(sequence + 10) == 1 &&
             first <= start + 256 && last >= finish - 256
        raise Invalid, 'Unsupported clip timeline'
      end
      [Clip.new(stream, pid, bytes), first]
    end

    def clip(id, start, ticks, pid)
      table = metadata('CLIPINF', "#{id}.clpi", 'HDMV')
      stream = File.join(@bd, 'STREAM', "#{id}.m2ts")
      packets = table.int(56)
      raise Invalid, 'Inconsistent 3D stream size' unless packets.positive? && packets * PACKET == File.size(stream)
      sequence = table.int(8)
      first, last = table.read(sequence + 18, 8).unpack('N2')
      unless table.byte(sequence + 5) == 1 && table.byte(sequence + 10) == 1 && (first - start).abs <= 256 && last > start
        raise Invalid, 'Unsupported clip start or clock sequence. Test stopped.'
      end
      if last <= start + ticks && last >= start + ticks - 256
        return [Clip.new(stream, pid, packets * PACKET), last - start]
      end

      # MVC stores its CPI in extension 2.6. A coarse entry supplies the
      # high bits of the PTS and source packet number for its fine entries.
      cpi = (pid == 0x1012 && table.extension(2, 6)) || table.int(16)
      pos = cpi + 6
      entry = Array.new(table.byte(pos + 1)) { |i| pos + 2 + i * 12 }.find { |p| table.short(p) == pid }
      raise Invalid, 'Missing 3D time index. Test stopped.' unless entry
      field = table.read(entry + 2, 6).unpack1('H*').to_i(16)
      coarse_count = (field >> 18) & 0xffff
      fine_count = field & 0x3ffff
      map = pos + table.int(entry + 8)
      fine = map + table.int(map)
      selected = nil
      previous = -1
      coarse_count.times do |i|
        point = map + 4 + i * 8
        header = table.int(point)
        high = (header & 0x3ffe) << 18
        spn = table.int(point + 4) & ~0x1ffff
        stop = i + 1 == coarse_count ? fine_count : table.int(point + 8) >> 14
        raise Invalid, 'Invalid 3D time index' unless (header >> 14) < stop && stop <= fine_count
        (header >> 14...stop).each do |j|
          lower = table.int(fine + 4 * j)
          pts = high + (((lower >> 17) & 0x7ff) << 8)
          packet = spn + (lower & 0x1ffff)
          raise Invalid, 'Invalid Blu-ray packet position' unless packet > previous && packet < packets
          previous = packet
          # Fine timestamps omit 8 low bits. Reserve those ticks too.
          break if pts + 255 > start + ticks
          selected = [Clip.new(stream, pid, packet * PACKET), pts - start] if pts > start
        end
      end
      raise Invalid, 'No safe cut within the requested duration. Test stopped.' unless selected && selected.last >= ticks - 2 * CLOCK
      selected
    end
  end
end
