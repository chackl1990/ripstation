# frozen_string_literal: true

require_relative 'iso_images'
require_relative 'media'

module RipStation
  # The queue stores the movie root, never the BDMV or VIDEO_TS directory.
  # Keep path parsing separate from IO so an offline share can be restored.
  module DiscFolders
    KINDS = %w[bluray_video bluray_3d bluray_uhd dvd_video].freeze
    BD = 'BDMV/index.bdmv'
    DVD = 'VIDEO_TS/VIDEO_TS.IFO'
    module_function

    def split(path)
      text = path.tr('\\', '/').sub(%r{/+\z}, '')
      marker = BD if text.sub!(%r{/BDMV(?:/index\.bdmv)?\z}i, '')
      marker = DVD if !marker && text.sub!(%r{/VIDEO_TS(?:/VIDEO_TS\.IFO)?\z}i, '')
      text += '/' if text.match?(/\A[A-Z]:\z/i)
      [IsoImages.path(text, folder: true), marker]
    end

    def index(root, kind)
      File.join(root.tr('\\', '/'), kind == 'dvd_video' ? DVD : BD).tr('/', '\\')
    end

    def source(raw, demo: false)
      path = IsoImages.path(raw, folder: true)
      return { source: IsoImages.path(path) } if path.match?(/\.iso\z/i)

      root, marker = split(path)
      raise Problem, 'Choose a movie folder' if root.empty?
      kind = if demo
               Demo.folder_kind(root)
             else
               detect(root.tr('\\', '/'), marker)
             end
      unless kind && (!marker || (marker == DVD) == (kind == 'dvd_video'))
        raise Problem, "Expected BDMV\\index.bdmv or VIDEO_TS\\VIDEO_TS.IFO in #{root}"
      end
      { source: root, folder_kind: kind }
    end

    def detect(root, marker = nil, names: nil)
      names ||= Dir.children(root) unless marker
      [BD, DVD].each do |candidate|
        next if marker && marker != candidate
        next if names && !names.any? { |name| name.casecmp?(File.dirname(candidate)) }
        file = File.join(root, candidate)
        next unless plain_directory?(File.dirname(file))
        next unless File.file?(file) && !File.symlink?(file)
        File.open(file, 'rb', &:stat)
        return candidate == DVD ? 'dvd_video' : Media.bluray_kind(File.join(root, 'BDMV'))
      end
      nil
    end

    def plain_directory?(path)
      return Windows.plain_directory?(path) if Gem.win_platform?
      File.directory?(path) && !File.symlink?(path)
    end

    # Stop at each movie, including its backup index and stream directories.
    # An explicitly selected UNC share root cannot be queried with GetFileAttributesW.
    def scan(path, recursive, limit, images_only: false)
      pending = [path]
      found = []
      add = lambda do |entry|
        raise Problem, "More than #{limit} sources. Select a smaller folder." if found.size >= limit
        found << entry
      end
      until pending.empty?
        folder = pending.pop
        next unless folder == path || plain_directory?(folder)
        names = Dir.children(folder)
        if !images_only && (kind = detect(folder, names: names))
          add.call(source: folder, folder_kind: kind)
        else
          names.each do |name|
            child = File.join(folder, name)
            if name.match?(/\.iso\z/i) && File.file?(child) && !File.symlink?(child)
              File.open(child, 'rb', &:stat) unless images_only
              add.call(source: child)
            elsif recursive && File.directory?(child)
              pending << child
            end
          end
        end
      end
      found.sort_by { |entry| entry[:source].downcase }
    end
  end
end
