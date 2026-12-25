# frozen_string_literal: true

require_relative 'store'

module RipStation
  class Conflict < Problem; end

  module Output
    module_function

    def suffix(cfg, disc)
      if Targets.preview?(cfg, disc)
        flat = Targets.playlist_2d?(cfg, disc)
        ending = flat ? '.TEST.mkv' : ".TEST#{BD3D.suffix(cfg)}.mkv"
        return ending unless cfg['quality_series']
        cfg = Video2D.encoder(cfg) if flat
        encoder = cfg.fetch('bd3d_encoder')
        unit = BD3D::ENCODERS.fetch(encoder)[:unit]
        layout = flat ? '2D' : cfg.fetch('sbs') == 'full' ? 'FSBS' : 'HSBS'
        return ".#{layout}.#{cfg['bd3d_codec'].upcase}.#{encoder.upcase}.#{unit}#{BD3D.level(cfg)}." \
               "#{cfg['bd3d_preset'].capitalize}#{'.IDR2s' if BD3D.qsv_compat?(cfg)}#{ending}"
      end
      Targets.mkv?(cfg, disc) || %w[audio mixed].include?(disc[:kind]) ? '' : '.iso'
    end

    # Accept a title, never a path. Preserve the release year, accents and
    # non-Latin characters when pasting a browser tab title.
    def title(raw, suffix)
      raise Problem, 'Enter a title of up to 1,000 characters' unless raw.is_a?(String) && raw.size <= 1000
      name = raw.unicode_normalize(:nfc).gsub(/[\p{Cc}\p{Cf}]/, ' ').strip
      if name.match?(%r{\A(?:[/\\]|[a-z]:[/\\])|(?:\A|[/\\])\.\.(?:[/\\]|\z)}i)
        raise Problem, 'Enter a title without a path'
      end
      name.sub!(/\s*[-–—|]\s*IMDb\s*\z/i, '')
      name.sub!(/(?:\.iso)+[. ]*\z/i, '') if suffix == '.iso'
      if suffix.end_with?('.mkv')
        name.sub!(/#{Regexp.escape(suffix)}[. ]*\z/i, '')
        name.sub!(/(?:\.TEST\.mkv)+[. ]*\z/i, '')
      end
      name.strip
    end

    def filename(raw, suffix)
      name = title(raw, suffix)
      name.gsub!(%r{\s*[:/\\|]+\s*}, ' - ')
      name.gsub!(/[<>?"*]/, '')
      name.gsub!(/[[:space:]]+/, ' ')
      name.strip!
      name.sub!(/[. ]+\z/, '')
      raise Problem, 'Enter a usable title' unless name.match?(/[^ .-]/)
      # Leave room for a numbered suffix and temporary files on Windows.
      if name.encode('UTF-16LE').bytesize > 320
        year = name[/ \(\d{4}\)\z/].to_s
        units = 160 - year.size
        name = name.delete_suffix(year).each_char.take_while do |char|
          units -= char.ord > 0xffff ? 2 : 1
          units >= 0
        end.join
        name = name.sub(/[. ]+\z/, '') + year
      end
      name = "_#{name}" if name.match?(/\A(?:con|prn|aux|nul|conin\$|conout\$|(?:com|lpt)[\d¹²³]) *(?:\.|\z)/i)
      name += '_' if suffix.empty? && name.match?(/\.partial\z/i)
      name + suffix
    end

    def with_name(path, name)
      path.sub(%r{[^/\\]+\z}) { name }
    end

    # Keep MakeMKV's title numbers, including gaps and three-digit numbers.
    # Only change the generated names in this job's own output folder.
    def name_titles(folder, title, previous: nil, tag: '')
      prefix = previous ? Regexp.escape(previous) : 'title'
      pattern = /\A#{prefix}((?:\.3D\.[HF]SBS)?_t\d+#{Regexp.escape(tag)}(?:\.incomplete)?\.mkv)\z/i
      Dir.children(folder).each do |file|
        suffix = file[pattern, 1]
        next unless suffix
        source = File.join(folder, file)
        next if File.symlink?(source) || !File.file?(source)
        target = File.join(folder, title + suffix)
        next if source == target || (Gem.win_platform? && source.casecmp?(target))
        move(source, target)
      end
    end

    def rename_existing(source, name, suffix, bytes, demo:)
      target = with_name(source, name)
      return target if demo
      folder = suffix.empty?
      valid = folder ? File.directory?(source) : File.file?(source) && File.size(source) == bytes
      valid &&= Windows.plain_directory?(source) if folder && Gem.win_platform?
      raise Problem, 'The original output is missing or changed' if !valid || File.symlink?(source)
      move_free(source, target, suffix)
    end

    # Windows MoveFileW and link(2) fail on collision. Serialize the
    # directory check for concurrent workers on non-Windows test hosts.
    DIR_LOCK = Mutex.new

    def move(source, target)
      if Gem.win_platform?
        Windows.publish(source, target)
      elsif File.directory?(source)
        DIR_LOCK.synchronize do
          raise Conflict, 'Target already exists' if File.exist?(target) || File.symlink?(target)
          File.rename(source, target)
        end
      else
        File.link(source, target)
        File.unlink(source)
      end
    rescue Errno::EEXIST
      raise Conflict, 'Target already exists'
    end

    def move_free(source, target, suffix)
      stem = target.delete_suffix(suffix)
      1.upto(10_000) do |n|
        candidate = n == 1 ? target : "#{stem} (#{n})#{suffix}"
        return candidate if source == candidate
        next if File.exist?(candidate) || File.symlink?(candidate)
        begin
          move(source, candidate)
          return candidate
        rescue Conflict
          next # A competing drive won this name after the existence check.
        end
      end
      raise Conflict, 'No free output name found'
    end
  end
end
