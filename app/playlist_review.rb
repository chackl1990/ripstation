# frozen_string_literal: true

require 'tmpdir'
require 'set'
require 'fileutils'

module RipStation
  # libbluray sees only the MPLS bytes we already read. Keep its native parser
  # outside the server process, with no second trip to the drive or NAS.
  class PlaylistReview
    TOOL = Gem.win_platform? ? File.expand_path('vendor/libbluray/bd_list_titles.exe', __dir__) : 'bd_list_titles'
    LIMIT = 32 * 1024 * 1024
    TIMEOUT = 15

    def initialize(cancel, log, tool: TOOL)
      @cancel, @log, @tool = cancel, log, tool
      @files = {}
      @bytes = 0
      @omitted = []
    end

    def capture(name, data)
      return if @bytes > LIMIT
      @bytes += data.bytesize
      @files[name.downcase] = data if @bytes <= LIMIT && name.match?(/\A\d{5}\.mpls\z/i)
    end

    def omit(name, seconds, segments, state, description)
      @omitted << { name: name, seconds: seconds, segments: segments, state: state, description: description }
    end

    def annotate(titles, excluded)
      excluded.concat(@omitted)
      return if @bytes.zero?
      raise Problem, 'playlist metadata exceeds 32 MiB' if @bytes > LIMIT

      relevant, main = self.class.parse(scan)
      @log.call("libbluray · #{main ? "Main feature candidate #{main}" : 'No main feature identified'} · " \
                "#{relevant.size} of #{@files.size} playlists retained by the duplicate filters")
      titles.each_value do |row|
        name = row[:name].downcase
        if main == name
          row[:main_feature] = true
        elsif !relevant.include?(name)
          row[:review] = true
          @log.call("Review #{name} · Not listed by libbluray · Keeping the RipStation selection")
        end
      end
      excluded.each do |row|
        next unless row[:name].downcase == main
        @log.call("libbluray candidate #{main} · Excluded by RipStation (#{row[:state]})")
        row[:review] = true
      end
    rescue Cancelled
      raise
    rescue Problem, SystemCallError, IOError, ArgumentError => e
      @log.call("libbluray review unavailable · #{e.message} · Using RipStation playlist analysis")
    ensure
      @files.clear
    end

    # bd_list_titles prints a one-based index into TITLES_RELEVANT.
    # Directory order varies by filesystem. An index is never an MPLS number.
    def self.parse(output)
      main = output[/^Main title:\s*(\d+)/, 1]
      entries = output.scan(/^index:\s*(\d+)\b[^\r\n]*\(playlist: (\d{5}\.mpls)\)/)
      names = entries.to_h
      unless names.any? && entries.size == names.size && (!main || names.key?(main))
        raise Problem, 'no consistent title list'
      end
      [names.values.to_set, names[main]]
    end

    private

    def scan
      Dir.mktmpdir('ripstation-playlists-') do |dir|
        folder = File.join(dir, 'BDMV', 'PLAYLIST')
        FileUtils.mkdir_p(folder)
        @files.each do |name, data|
          check!
          File.binwrite(File.join(folder, name), data)
        end
        output = File.join(dir, 'titles.txt')
        env = { 'BD_DEBUG_MASK' => '0', 'BD_DEBUG_FILE' => nil }
        pid = Process.spawn(env, @tool, '.', chdir: dir, in: File::NULL, out: output, err: File::NULL)
        waiter = Process.detach(pid)
        begin
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + TIMEOUT
          until waiter.join(0.1)
            check!
            raise Problem, 'title scan timed out' if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
          end
          raise Problem, "title scan failed (#{waiter.value})" unless waiter.value.success?
          check!
          File.binread(output)
        ensure
          if waiter.alive?
            begin
              Process.kill('KILL', pid)
            rescue Errno::ESRCH
              # The process exited just before cancellation.
            end
            waiter.join
          end
        end
      end
    end

    def check!
      raise Cancelled, 'Cancelled by operator' if @cancel.call
    end
  end
end
