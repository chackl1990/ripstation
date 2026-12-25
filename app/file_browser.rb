# frozen_string_literal: true

require_relative 'iso_queue'
require_relative 'file_listing'

module RipStation
  class SmbLoginRequired < Problem
    attr_reader :target

    def initialize(target, message = 'Sign in to this server to continue.')
      @target = target
      super(message)
    end
  end

  class FileBrowser
    HOST = /\A[a-z0-9_-][a-z0-9_.-]{0,252}\z/i
    SERVER = /\A\\\\([^\\]+)\\?\z/
    TYPES = %w[folder iso job exe].freeze

    def initialize(home, station, native: nil)
      @file = File.join(home, 'config', 'nas.json')
      @station = station
      @demo = station.demo
      @lock = Mutex.new
      @saved = File.exist?(@file) ? JSON.parse(File.binread(@file)) : {}
      @connected = {}
      @folders = {}
      if native
        @native = native
      elsif Gem.win_platform? && !@demo
        require_relative 'windows_smb'
        @native = WindowsSmb
      end
    end

    def network(discover: false)
      hosts = []
      if discover
        hosts = @demo ? %w[NAS Studio] : IsoImages.windows('discover').fetch(:hosts)
        hosts = hosts.select { |h| h.is_a?(String) && h.match?(HOST) }.uniq(&:downcase).sort_by(&:downcase)
      end
      { saved: @saved, hosts: hosts, demo: @demo }
    end

    def bookmark(host, name)
      validate_host(host)
      unless name.nil? || (name.is_a?(String) && name.strip.length.between?(1, 80) && !name.match?(/\p{Cc}/))
        raise Problem, 'Enter a display name up to 80 characters'
      end
      @lock.synchronize do
        raise Problem, 'Connect to this server first' unless @saved.key?(host.downcase)
        save(name ? @saved.merge(host.downcase => name.strip) : @saved.except(host.downcase))
      end
      network
    end

    def connect(data)
      target, user, password, remember = data.values_at('target', 'user', 'password', 'remember')
      unless data.keys.sort == %w[password remember target user] && user.is_a?(String) &&
             user.strip.length.between?(1, 513) && !user.match?(/\p{Cc}/) && password.is_a?(String) &&
             password.length.between?(1, 512) && !password.include?("\0") && [true, false].include?(remember)
        raise Problem, 'Enter a username and password'
      end
      path = normalize(target)
      raise Problem, 'Choose an SMB server or share' unless path.start_with?('\\\\') && target_for(path) == path
      if @demo
        @lock.synchronize { @connected[host_for(path).downcase] = true }
      else
        @native.connect(path, user.strip, password, remember)
      end
      remember_server(path)
      network
    ensure
      password.clear if password.is_a?(String) && !password.frozen?
    end

    def browse(data)
      type, query, offset = data.values_at('type', 'query', 'offset')
      unless TYPES.include?(type) && query.is_a?(String) && query.size <= 255 && !query.match?(/\p{Cc}/) &&
             offset.is_a?(Integer) && offset.between?(0, 10_000_000)
        raise Problem, 'Invalid file browser request'
      end
      path = normalize(data['path'], local: type == 'exe')
      result = access(path) do
        if path.empty? && type == 'iso' && query.empty?
          @station.browse_isos('', 0)
        elsif path.match?(SERVER)
          names = @demo ? %w[Films Music Rips] : @native.shares(path)
          FileListing.page(path, '', names.map { |name| { name: name, folder: true } }, query, offset)
        elsif @demo
          demo_folder(path, type, query, offset)
        else
          FileListing.browse(@native, path, type, query, offset)
        end
      end
      folder = result[:path]
      if folder.start_with?('\\\\') && !folder.match?(SERVER) && folder[2..].split('\\').length == 2
        result[:parent] = "\\\\#{host_for(folder)}"
      end
      server = folder.match?(SERVER)
      result.merge(server: server, saved: type == 'exe' ? {} : @saved, demo: @demo)
    end

    def mkdir(raw, name)
      parent = normalize(raw)
      unless !parent.empty? && !parent.match?(SERVER) && name.is_a?(String) && name.length.between?(1, 255) &&
             name == name.strip && !name.match?(/[\\\/]/)
        raise Problem, 'Select a destination and enter a single folder name'
      end
      path = IsoImages.path(parent.delete_suffix('\\') + '\\' + name, folder: true)
      access(parent) do
        if @demo
          @lock.synchronize { (@folders[parent.downcase] ||= []) << name }
        else
          Dir.mkdir(path)
        end
      end
      { path: path }
    end

    def write_test(raw, kind)
      path = normalize(raw)
      raise Problem, 'Choose a destination folder' if path.empty? || path.match?(SERVER)
      access(path) do
        raise Problem, 'Write tests are disabled in simulation' if @demo
        Targets.test_write(path, kind)
      end
    end

    # Check pasted images too, before they enter the queue. No mounting or
    # shell command is needed to verify read access.
    def check_files(paths)
      raise Problem, 'Choose ISO files' unless paths.is_a?(Array) && paths.size.between?(1, 1000)
      paths.each do |raw|
        path = normalize(IsoImages.path(raw))
        access(path) { File.open(path, 'rb', &:stat) unless @demo }
      end
      { ok: true }
    end

    # A nil recursion flag is the single-source picker for quality tests.
    # Scan and deduplicate only this selection. Later submissions may repeat it.
    def job_sources(paths, recursive)
      limit = IsoQueue::MAX_JOBS
      unless paths.is_a?(Array) && paths.size.between?(1, limit) && [nil, true, false].include?(recursive)
        raise Problem, "Select between 1 and #{limit} sources"
      end
      found = {}
      paths.each do |raw|
        path = normalize(raw)
        raise Problem, 'Choose a movie folder or ISO file' if path.empty? || path.match?(SERVER)
        rows = access(path) { resolve_sources(path, recursive, limit) }
        raise Problem, "No ISO, BDMV or VIDEO_TS found in #{path}" if rows.empty?
        rows.each do |row|
          source = IsoImages.path(row[:source], folder: !!row[:folder_kind])
          key = source.downcase
          next if found.key?(key)
          raise Problem, "Select up to #{limit} sources" if found.size >= limit
          found[key] = row.merge(source: source)
        end
      end
      { sources: found.values }
    end

    private

    def resolve_sources(path, recursive, limit)
      root, marker = DiscFolders.split(path)
      if marker || recursive.nil? || path.match?(/\.iso\z/i) || (@demo && Demo.folder_kind(root))
        item = DiscFolders.source(path, demo: @demo)
        File.open(item[:source], 'rb', &:stat) unless @demo || item[:folder_kind]
        [item]
      elsif @demo
        Demo.scan_movies(root, recursive)
      else
        DiscFolders.scan(root.tr('\\', '/'), recursive, limit)
      end
    end

    def save(servers)
      tmp = @file + '.new'
      File.binwrite(tmp, JSON.pretty_generate(servers))
      File.rename(tmp, @file)
      @saved = servers
    end

    def validate_host(host)
      raise Problem, 'Enter a server name or IP address' unless host.is_a?(String) && host.match?(HOST)
    end

    def host_for(path) = path[2..].split('\\').first
    def target_for(path) = '\\\\' + path[2..].split('\\').first(2).join('\\')

    def remember_server(path)
      return unless path.start_with?('\\\\')
      host = host_for(path)
      @lock.synchronize do
        save(@saved.merge(host.downcase => host)) unless @saved.key?(host.downcase)
      end
    end

    def normalize(raw, local: false)
      raise Problem, 'File browsing requires Windows' unless @demo || @native
      raise Problem, 'Enter a local or UNC path' unless raw.is_a?(String) && raw.size <= 4096
      path = raw.strip.sub(/\A"([^"]+)"\z/, '\1').tr('/', '\\')
      return '' if path.empty?
      if local && !path.match?(/\A[A-Za-z]:\\/)
        raise Problem, 'Choose a local EXE on the station PC'
      end
      if (server = SERVER.match(path))
        validate_host(server[1])
        return "\\\\#{server[1]}"
      end
      path = IsoImages.path(path, folder: true)
      path = IsoImages.path(@native.mapped(path), folder: true) unless local || @demo
      validate_host(host_for(path)) if path.start_with?('\\\\')
      path
    end

    def access(path)
      unc = path.start_with?('\\\\')
      if @demo && unc && host_for(path).casecmp?('Studio') && !@connected['studio']
        raise SmbLoginRequired.new(target_for(path))
      end
      result = yield
      remember_server(path)
      result
    rescue IsoImages::PathError, SystemCallError => e
      raise unless unc && !@demo
      code = e.is_a?(IsoImages::PathError) ? e.code : @native.path_error(path)
      @native.check_access(code, target_for(path))
      if e.is_a?(Errno::EACCES) || e.is_a?(Errno::EPERM)
        raise SmbLoginRequired.new(target_for(path))
      end
      raise
    end

    # Simulation never contacts the network or opens a user-provided path.
    def demo_folder(path, type, query, offset)
      if path.match?(/(?:\.(iso|exe)|\\index\.bdmv|\\video_ts\.ifo)\z/i)
        raise Problem, 'Choose a file of the requested type' unless FileListing.selectable?(path, type)
        selected = path
        path = FileListing.parent_of(path)
      end
      folders = case path.downcase
                when '' then ['D:\\']
                when 'd:\\' then %w[Images Programs Rips]
                when 'd:\rips' then %w[Films Music]
                else []
                end
      rows = (folders + @folders.fetch(path.downcase, [])).map { |name| { name: name, folder: true } }
      if type == 'job'
        rows << { name: 'Movies', folder: true } if path.casecmp?('D:\\')
        if path.casecmp?('D:\Movies') || path.downcase.end_with?('\films')
          Demo::MOVIES.each_key { |name| rows << { name: name, folder: true } }
        elsif (kind = Demo.folder_kind(path))
          rows << { name: kind == 'dvd_video' ? 'VIDEO_TS' : 'BDMV', folder: true }
        elsif path.match?(/\\(?:BDMV|VIDEO_TS)\z/i)
          rows << { name: path.match?(/BDMV\z/i) ? 'index.bdmv' : 'VIDEO_TS.IFO', folder: false, bytes: 4096 }
        end
      end
      if %w[iso job].include?(type) && (path.casecmp?('D:\Images') || path.downcase.end_with?('\films'))
        rows.concat(@station.browse_isos('D:\Images', 0)[:entries])
      elsif type == 'exe' && path.casecmp?('D:\Programs')
        rows << { name: 'Sample Helper.exe', folder: false, bytes: 1_048_576 }
      end
      FileListing.page(path, FileListing.parent_of(path), rows, query, offset, selected)
    end
  end
end
