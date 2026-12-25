# frozen_string_literal: true

require_relative 'runtime_log'

module RipStation
  # The drive view joins the same files in completion order. There is only
  # one copy of each diagnostic, including after a rename or a failed job.
  class JobLog
    SOURCE = /(?:[A-Z]|Folder[1-9]\d?)/
    ID = /\A#{SOURCE}-[0-9a-f]{24}\z/
    FILE = /\Ajob-#{SOURCE}-[0-9a-f]{24}\.txt\z/
    attr_reader :id, :timestamp_jump, :input_errors

    def self.names(folder)
      Dir.children(folder).grep(FILE)
    end

    def self.available?(folder, id)
      return false unless ID.match?(id)
      File.lstat(File.join(folder, "job-#{id}.txt")).file?
    rescue SystemCallError
      false
    end

    def self.paths(folder, key)
      names = if ID.match?(key)
                ["job-#{key}.txt"]
              elsif /\A#{SOURCE}\z/.match?(key)
                names(folder).select { |name| name.start_with?("job-#{key}-") }
              else
                []
              end
      names.filter_map do |name|
        path = File.join(folder, name)
        [File.mtime(path), path] if File.file?(path) && !File.symlink?(path)
      rescue Errno::ENOENT
        nil
      end.sort.map(&:last)
    end

    def self.tail(paths, limit: 192 * 1024)
      text = ''.b
      paths.reverse_each do |path|
        break if text.bytesize >= limit
        File.open(path, 'rb') do |file|
          file.seek([file.size - (limit - text.bytesize), 0].max)
          text.prepend(file.read(limit - text.bytesize).to_s)
        end
      rescue Errno::ENOENT
        next
      end
      text.force_encoding('UTF-8').scrub
    end

    def self.stream(paths)
      return enum_for(:stream, paths) unless block_given?

      paths.each do |path|
        File.open(path, 'rb') do |file|
          while (chunk = file.read(64 * 1024))
            yield chunk
          end
        end
      rescue Errno::ENOENT
        next # A log may have expired during the download.
      end
    end

    # Keep parsing FFmpeg diagnostics even for a worker without a log file.
    def initialize(folder = nil, id = nil)
      if folder || id
        raise ArgumentError unless ID.match?(id)
        @id = id
        @path = File.join(folder, "job-#{id}.txt")
      end
      @pending = ''.b
      @stats = {}
      start_encode
    end

    def write(text, source = 'RipStation')
      return if @failed || !@path
      line = text.to_s.b.byteslice(0, 4096).force_encoding('UTF-8').scrub.delete("\0").strip
      return if line.empty?
      RuntimeLog::LOCK.synchronize do
        return if File.symlink?(@path)
        File.open(@path, 'ab') { |file| file.write("#{Time.now.iso8601(3)} [#{source}] #{line}\r\n") }
      end
    rescue SystemCallError, IOError
      # A logging problem must never block the FFmpeg reader or fail the rip.
      @failed = true
    end

    def start_encode
      @timestamp_jump = false
      @input_errors = { count: 0 }
      @position = nil
      @pending.clear
      @stats.clear
    end

    # Preserve the progress protocol and errors for the existing job parser,
    # even when a read splits an FFmpeg line or a UTF-8 character.
    def feed(bytes, final: false)
      @pending << bytes
      lines = @pending.split(/[\r\n]+/, -1)
      @pending = final ? ''.b : lines.pop || ''.b
      @pending = @pending.byteslice(0, 4096) if @pending.bytesize > 4096
      output = ''.b
      lines.each do |line|
        next if line.empty?
        if (pair = line.match(/\A(\w+)=(.*)/))
          @stats[pair[1]] = pair[2].strip
          @position = pair[2].to_i.fdiv(1_000_000) if pair[1] == 'out_time_us'
          if pair[1] == 'progress'
            stats = %w[frame fps out_time bitrate speed].filter_map { |k| "#{k}=#{@stats[k]}" if @stats[k] }
            write(stats.join(' '), 'FFmpeg')
            @stats.clear
          end
        else
          write(line, 'FFmpeg')
          @timestamp_jump = true if line.include?('Starting new cluster due to backward timestamp jump')
          # Keep only the first location and the count, even for long bursts
          # of corrupt packets. The muxer may still exit successfully.
          if (packet = line.match(/Packet corrupt \(stream = (\d+), dts = ([^)]+)\)/i))
            if @input_errors[:count].zero?
              @input_errors.merge!(stream: packet[1].to_i, dts: Integer(packet[2], exception: false), position: @position)
            end
            @input_errors[:count] += 1
          elsif line.match?(/corrupt input packet in stream|\[in#.*?\].*(?:error during demuxing|error demuxing input|input\/output error)/i)
            @input_errors[:read_failed] = true
            @input_errors[:position] ||= @position
          elsif line.match?(/\[out#.*?\].*\[(?:error|fatal|panic)\]|error (?:writing|muxing|submitting a packet)/i)
            @input_errors[:output_failed] = true
          end
          next if line.match?(/\[(?:info|warning|verbose)\]/)
          line = line.sub(/\[(?:error|fatal|panic)\]\s*/, '')
        end
        output << line << "\n"
      end
      @stats.clear if final
      output
    end
  end
end
