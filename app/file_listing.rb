# frozen_string_literal: true

module RipStation
  # The shared picker and the ISO API use the same Windows directory listing.
  module FileListing
    PAGE_SIZE = 250
    module_function

    def browse(native, path, type, query, offset)
      if path.empty?
        drives = native.roots
        drives = drives.select { |root| native.local_drive?(root) } if type == 'exe'
        return page('', '', drives.map { |name| { name: name, folder: true } }, query, offset)
      end

      path = path.sub(/\\+\z/, '')
      path += '\\' if path.end_with?(':')
      native.require_local!(path) if type == 'exe'
      # GetFileAttributesW cannot query the root of a network share.
      unless path.match?(/\A\\\\[^\\]+\\[^\\]+\z/) || native.directory?(path)
        raise Problem, 'Choose a file of the requested type or a folder.' unless selectable?(path, type)
        selected = path
        path = parent_of(path)
      end
      entries = []
      native.each_entry(path) do |name, folder, size|
        if folder
          entries << { name: name, folder: true }
        elsif type != 'folder' && selectable?("#{path}\\#{name}", type)
          entries << { name: name, folder: false, bytes: size }
        end
      end
      page(path, parent_of(path), entries, query, offset, selected)
    end

    def selectable?(path, type)
      case type
      when 'iso' then path.match?(/\.iso\z/i)
      when 'exe' then path.match?(/\.exe\z/i)
      when 'job' then path.match?(/(?:\.iso|\\BDMV\\index\.bdmv|\\VIDEO_TS\\VIDEO_TS\.ifo)\z/i)
      else false
      end
    end

    def parent_of(path)
      return '' if path.size == 3
      parent = path.rpartition('\\').first
      parent.end_with?(':') ? parent + '\\' : parent
    end

    def page(path, parent, entries, query, offset, selected = nil)
      search = query.downcase
      rows = entries.select { |entry| entry[:name].downcase.include?(search) }
      rows.sort_by! { |entry| [entry[:folder] ? 0 : 1, entry[:name].downcase] }
      if selected
        name = selected.rpartition('\\').last
        index = rows.index { |entry| entry[:name].casecmp?(name) }
        offset = index - index % PAGE_SIZE if index
      end
      { path: path, parent: parent, entries: rows.slice(offset, PAGE_SIZE) || [], total: rows.length,
        offset: offset, selected: selected }
    end
  end
end
