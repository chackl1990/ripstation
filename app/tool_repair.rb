# frozen_string_literal: true

require 'fileutils'
require 'open3'
require 'rbconfig'
require 'tmpdir'
require 'digest'
require_relative 'store'
require_relative 'tool_versions'
require_relative 'encoder_probe'

module RipStation
  # Only packages from install/packages.json can be recovered. Third-party
  # programs configured by the admin are never downloaded or repaired.
  class ToolRepair
    NAMES = { dd: 'dd', cue: 'CUETools', ffmpeg: 'FFmpeg and FFprobe', mvc: 'MVCSource',
              mkvmerge: 'MKVToolNix', avisynth: 'AviSynth+ x64', makemkv: 'MakeMKV' }.freeze
    SETUPS = %i[avisynth makemkv].freeze
    SCRIPT_TRACE_BYTES = 16 * 1024

    def initialize(home, tools, journal)
      @home, @tools, @journal = home, tools, journal
      @lock = Mutex.new
      @workers, @setups = {}, {}
      @versions, @checked = {}, {}
      @closing = false
    end

    def start
      repairs = NAMES.each_key.filter_map { |key| schedule(key) }
      @lock.synchronize { scan_encoders }
      current_versions = versions
      @lock.synchronize do
        @after_repair ||= Thread.new { finish_startup(repairs) } unless @closing
      end
      current_versions
    end

    def encoder_results
      @lock.synchronize { @encoders&.transform_values(&:dup) }
    end

    def retry_tool(name)
      key = name == 'ffprobe' ? :ffmpeg : NAMES.keys.find { |k| k.to_s == name }
      raise Problem, 'Unknown tool' unless key
      schedule(key)
    end

    def status
      @lock.synchronize do
        @tools.to_h do |key, path|
          bundle = key == :ffprobe ? :ffmpeg : key
          state = if @workers.key?(bundle)
                    'repairing'
                  elsif bundle == :ffmpeg && @legacy_ffmpeg
                    'missing'
                  elsif present?(path)
                    'installed'
                  elsif @setups[key] && present?(@setups[key])
                    'setup'
                  else
                    'missing'
                  end
          [key, state]
        end
      end
    end

    # Run probes outside both the web request and the repair lock. A repaired
    # or replaced file is checked again, even if the last probe failed.
    def versions
      @lock.synchronize do
        return @versions.dup if @closing || @checking&.alive?
        changed = @tools.filter_map do |key, path|
          next if @workers.key?(key == :ffprobe ? :ffmpeg : key)
          stat = File.stat(path) if path
          fingerprint = [stat.size, stat.mtime, stat.ino] if stat&.size&.positive?
          next if @checked[key] == fingerprint
          @versions.delete(key)
          @checked[key] = fingerprint
          [key, path] if fingerprint
        rescue SystemCallError
          @versions.delete(key)
          @checked.delete(key)
          nil
        end
        unless changed.empty?
          @checking = Thread.new do
            changed.each do |key, path|
              break if @closing
              begin
                version = ToolVersions.read(key, path)
              rescue StandardError => e
                @journal&.log("Cannot check #{key} version · #{e.message}", nil, 'warning')
                version = nil
              end
              @lock.synchronize { @versions[key] = version }
            end
          end
        end
        @versions.dup
      end
    end

    # Keep unrelated drives and the web server available during a download.
    def waiting_for(disc, cfg)
      needed = if cfg.dig('video_formats', disc[:kind]) == 'mkvmerge'
                 %i[mkvmerge ffmpeg]
               elsif Targets.playlist_2d?(cfg, disc)
                 disc[:kind] == 'bluray_uhd' && Targets.pool(cfg, disc) == 'max_copy_jobs' ? %i[ffmpeg mkvmerge] : [:ffmpeg]
               elsif Targets.preview?(cfg, disc) || Targets.encode_3d?(cfg, disc)
                 %i[mvc ffmpeg avisynth]
               elsif Targets.mkv?(cfg, disc)
                 disc[:kind] == 'vcd' ? [:ffmpeg] : %i[makemkv ffmpeg]
               elsif %w[audio mixed].include?(disc[:kind])
                 %i[cue ffmpeg]
               else
                 cfg['iso_reader'] == 'dd' ? [:dd] : []
               end
      @lock.synchronize do
        waiting = needed.find { |key| @workers.key?(key) }
        return NAMES[waiting] if waiting
        # Avoid competing for the last available hardware session at startup.
        return '3D encoders' if needed.include?(:mvc) && cfg['bd3d_encoder'] != 'cpu' && @scanning&.alive?
        '2D encoders' if Targets.encode_2d?(cfg, disc) && cfg['video2d_encoder'] != 'cpu' && @scanning&.alive?
      end
    end

    def stop
      workers = @lock.synchronize do
        @closing = true
        @workers.values + [@checking, @scanning, @after_repair].compact
      end
      workers.each(&:join)
    end

    private

    def finish_startup(repairs)
      # Workers need the lock to unregister before they can exit.
      repairs.each(&:join)
      ready = @lock.synchronize do
        !@closing && @workers.empty? && NAMES.each_key.all? { |key| installed?(key) }
      end
      return unless ready

      after_tools_ready
      run_startup_scripts unless @closing
    rescue StandardError => e
      @journal&.log("Tool startup failed · #{e.message}", nil, 'error')
    end

    def run_startup_scripts
      folder = File.expand_path('scripts/after_tools_ready', @home)
      FileUtils.mkdir_p(folder)
      names = Dir.children(folder).grep(/\.rb\z/i)
      names.sort_by { |name| [name.downcase, name] }.each do |name|
        break if @closing
        begin
          path = File.join(folder, name)
          next unless File.lstat(path).file?

          @journal&.log("Starting Ruby script · #{name}")
          status, trace = run_startup_script(path)
          next if @closing || status.success?
          reason = status.exitstatus ? "exit #{status.exitstatus}" : "signal #{status.termsig}"
          trace = 'No diagnostic output on stderr.' if trace.empty?
          log_script_failure(name, reason, trace)
        rescue StandardError => e
          log_script_failure(name, 'execution error', e.full_message(highlight: false))
        end
      end
    end

    def log_script_failure(name, reason, trace)
      @journal&.log("Ruby script failed · #{name} · #{reason}\n#{trace}", nil, 'error',
                    limit: SCRIPT_TRACE_BYTES + 1024)
    end

    def script_message(name, level, line)
      @journal&.log("#{name} · #{line.strip}", nil, level) unless line.strip.empty?
    rescue SystemCallError, IOError
      # Keep draining the child even if the journal becomes unavailable.
    end

    # Isolate each script's globals and exit status from the station process.
    def run_startup_script(path)
      name = File.basename(path)
      helper = File.join(__dir__, 'script_log.rb')
      Open3.popen3(RbConfig.ruby, '-r', helper, '--', path, chdir: @home) do |input, output, errors, child|
        input.close
        # Drain both pipes concurrently. Keep normal output out of the error log.
        trace = ''.b
        truncated = false
        stdout = Thread.new do
          output.binmode.each_line(8192) do |bytes|
            line = bytes.force_encoding('UTF-8').scrub
            tag = line.match(/\A\x1eRipStation:(info|error|debug) /)
            level = tag ? tag[1] : 'info'
            line = line.delete_prefix(tag[0]) if tag
            $stdout.write(line)
            script_message(name, level, line)
          end
        end
        stderr = Thread.new do
          errors.binmode.each_line(8192) do |line|
            trace << line
            if trace.bytesize > SCRIPT_TRACE_BYTES
              trace = trace.byteslice(-SCRIPT_TRACE_BYTES, SCRIPT_TRACE_BYTES)
              truncated = true
            end
            line = line.force_encoding('UTF-8').scrub
            $stderr.write(line)
            script_message(name, 'warning', line)
          end
        end
        begin
          until child.join(0.25)
            next unless @closing
            Process.kill('KILL', child.pid)
            break
          end
        rescue Errno::ESRCH
          # The script ended between the join and the shutdown signal.
        end
        status = child.value
        # A program launched by the script may still hold the pipe open.
        [stdout, stderr].each { |reader| reader.join(1) || reader.kill.join }
        detail = trace.force_encoding('UTF-8').scrub.strip
        [status, truncated ? "… Earlier output omitted …\n#{detail}" : detail]
      end
    end

    def after_tools_ready
      ffmpeg_path = @tools[:ffmpeg]
      if ffmpeg_path && !ffmpeg_path.empty?
        ffmpeg_dir = File.dirname(ffmpeg_path)
        src_dll = 'C:/Program Files (x86)/MakeMKV/libmmbd64.dll'
        dst_dll = File.join(ffmpeg_dir, 'libaacs.dll')
        FileUtils.cp(src_dll, dst_dll) if File.exist?(src_dll)
      end
    end

    # Called under the repair lock. The short probes run serially off the
    # request thread. A job always rechecks its own settings before reading.
    def scan_encoders
      ffmpeg = @tools[:ffmpeg]
      return if @closing || @workers.key?(:ffmpeg) || @scanning&.alive? || !installed?(:ffmpeg)
      @encoders = BD3D::ENCODERS.values.to_h { |spec| [spec[:name], {}] }
      @scanning = Thread.new do
        BD3D::ENCODERS.each do |encoder, spec|
          %w[h264 h265].product(%w[half full]).each do |codec, layout|
            break if @closing
            cfg = DEFAULTS.merge('bd3d_encoder' => encoder, 'bd3d_codec' => codec, 'sbs' => layout)
            result = begin
              EncoderProbe.check!(ffmpeg, cfg) { @closing }
              true
            rescue EncoderError => e
              e.message
            end
            @lock.synchronize { @encoders[spec[:name]]["#{codec}_#{layout}"] = result }
          end
        end
      rescue Cancelled
        # Server shutdown interrupted the current check.
      end
    end

    def present?(path)
      path && File.file?(path) && File.size?(path)
    end

    def installed?(key)
      return present?(@tools[key]) unless key == :ffmpeg
      return false unless present?(@tools[:ffmpeg]) && present?(@tools[:ffprobe])
      @legacy_ffmpeg = essentials?
      !@legacy_ffmpeg
    end

    def essentials?
      return false unless Gem.win_platform?
      packages = File.join(@home, 'install', 'packages.json')
      return false unless File.file?(packages)
      old = JSON.parse(File.read(packages)).dig('ffmpeg', 'essentials') || {}
      %i[ffmpeg ffprobe].any? do |name|
        file = @tools[name]
        package = old[name.to_s]
        next false unless package
        stat = File.stat(file)
        next false unless stat.size == package['bytes']
        @digests ||= {}
        digest = @digests[[file, stat.size, stat.mtime]] ||= Digest::SHA256.file(file).hexdigest
        digest == package['sha256']
      end
    rescue SystemCallError, JSON::ParserError
      false
    end

    def schedule(key)
      @lock.synchronize do
        return @workers[key] if @workers.key?(key)
        return if @closing || installed?(key)
        @workers[key] = Thread.new do
          repair(key)
        rescue StandardError => e
          @journal&.log("#{NAMES[key]} repair failed · #{e.message}", nil, 'error')
        ensure
          @lock.synchronize do
            @workers.delete(key)
            scan_encoders if key == :ffmpeg && installed?(key)
          end
        end
      end
    end

    def repair(key)
      reason = key == :ffmpeg && essentials? ? 'Essentials upgrade' : 'missing'
      @journal&.log("#{NAMES[key]} #{reason} · Preparing verified package")
      temp = File.join(@home, 'tmp')
      FileUtils.mkdir_p(temp)
      Dir.mktmpdir("repair-#{key}-", temp) { |stage| run_installer(key, stage) }
      if SETUPS.include?(key)
        package = JSON.parse(File.read(File.join(@home, 'install', 'packages.json'))).fetch(key.to_s)
        setup = File.join(@home, 'tools', 'setup', File.basename(package.fetch('url')))
        raise Problem, 'Installer checksum mismatch' unless Digest::SHA256.file(setup).hexdigest == package['sha256']
        @lock.synchronize { @setups[key] = setup }
        @journal&.log("#{NAMES[key]} setup ready · Run #{setup.tr('/', '\\')} on this PC and restart RipStation", nil, 'warning')
      else
        raise Problem, 'Required files still missing' unless installed?(key)
        @journal&.log("#{NAMES[key]} installed", nil, 'success')
      end
    end

    def run_installer(key, stage)
      system32 = File.join(ENV.fetch('SystemRoot'), 'System32')
      shell = File.join(system32, 'WindowsPowerShell', 'v1.0', 'powershell.exe')
      script = File.join(@home, 'install', 'repair.ps1')
      output = File.join(stage, 'result.txt')
      pid = Process.spawn(shell, '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'RemoteSigned',
                          '-File', script, '-Tool', key.to_s, '-Stage', stage, chdir: @home,
                          in: File::NULL, out: output, err: [:child, :out])
      child = Process.detach(pid)
      until child.join(0.25)
        next unless @closing
        # Stop just this helper and its curl/tar child before removing staging.
        system(File.join(system32, 'taskkill.exe'), '/PID', pid.to_s, '/T', '/F', out: File::NULL, err: File::NULL)
        child.join
        raise Problem, 'Interrupted by station shutdown'
      end
      return if child.value.success?
      detail = File.binread(output).force_encoding('UTF-8').scrub.lines.map(&:strip).reject(&:empty?).last
      detail = detail.to_s.delete_prefix('Repair failed: ')
      raise Problem, detail.empty? ? "PowerShell exit #{child.value.exitstatus}" : detail
    end
  end
end
