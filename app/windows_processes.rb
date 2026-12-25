# frozen_string_literal: true

require 'ffi'
require 'open3'
require_relative 'process_config'
require_relative 'windows_smb'

module RipStation
  # The interactive station account supplies the session and access rights.
  # Never request debug privileges, signal a process by name, or use a shell.
  class WindowsProcesses
    extend FFI::Library
    ffi_lib 'kernel32'
    attach_function :pids, :K32EnumProcesses, %i[pointer uint pointer], :int
    attach_function :session_id, :ProcessIdToSessionId, %i[uint pointer], :int
    attach_function :open_process, :OpenProcess, %i[uint int uint], :intptr_t
    attach_function :close_handle, :CloseHandle, [:intptr_t], :int
    attach_function :image_name, :QueryFullProcessImageNameW, %i[intptr_t uint pointer pointer], :int
    attach_function :process_times, :GetProcessTimes, %i[intptr_t pointer pointer pointer pointer], :int
    attach_function :terminate, :TerminateProcess, %i[intptr_t uint], :int
    attach_function :create, :CreateProcessW, %i[pointer pointer pointer pointer int uint pointer pointer pointer pointer], :int,
                    blocking: true
    ffi_lib 'user32'
    callback :window_proc, %i[intptr_t intptr_t], :int
    attach_function :windows, :EnumWindows, %i[window_proc intptr_t], :int
    attach_function :owner, :GetWindowThreadProcessId, %i[intptr_t pointer], :uint
    attach_function :post, :PostMessageW, %i[intptr_t uint uintptr_t intptr_t], :int

    QUERY = 0x1000 # PROCESS_QUERY_LIMITED_INFORMATION
    TERMINATE = 1
    WM_CLOSE = 0x0010

    # Inspect the inherited token, without enabling privileges or logging other rights.
    def self.power_context
      session = FFI::MemoryPointer.new(:uint)
      id = session_id(Process.pid, session).zero? ? 'unknown' : session.read_uint
      exe = File.join(ENV.fetch('SystemRoot'), 'System32', 'whoami.exe')
      output, status = Open3.capture2e(exe, '/priv', '/fo', 'csv', '/nh', binmode: true)
      right = if !status.success? || output.strip.empty?
                'unknown'
              elsif output.match?(/\bSeShutdownPrivilege\b/i)
                'present'
              else
                'missing'
              end
      "Windows session #{id} · SeShutdownPrivilege #{right}"
    rescue SystemCallError, KeyError
      'Windows session details unavailable'
    end

    def snapshot
      session = FFI::MemoryPointer.new(:uint)
      raise Problem, 'Cannot identify the Windows session' if WindowsProcesses.session_id(Process.pid, session).zero?
      ours = session.read_uint
      inventory = Hash.new { |hash, key| hash[key] = [] }
      buffer = FFI::MemoryPointer.new(:uint16, 32_768)
      process_ids.each do |pid|
        next if pid.zero? || WindowsProcesses.session_id(pid, session).zero? || session.read_uint != ours
        inspect_process(pid, buffer) do |_handle, path, created|
          inventory[path] << [pid, created] if ProcessConfig.executable?(path)
        end
      end
      raise Problem, 'Cannot read the Windows process list' if inventory.empty?
      inventory
    end

    def launch(path, arguments)
      WindowsSmb.require_local!(path)
      # Explicit application name and writable Unicode command line. STARTUPINFOW
      # and PROCESS_INFORMATION have fixed sizes in the shipped x64 runtime.
      startup = FFI::MemoryPointer.new(:char, 104)
      startup.write_uint(startup.size)
      result = FFI::MemoryPointer.new(:char, 24)
      command = %("#{path}" #{arguments})
      directory = path[0..path.rindex('\\')]
      ok = WindowsProcesses.create(wide(path), wide(command), nil, nil, 0, 0, nil, wide(directory), startup, result)
      raise Problem, "Cannot start program (Windows #{FFI::LastError.winapi_error})" if ok.zero?
      WindowsProcesses.close_handle(result.get_int64(0))
      WindowsProcesses.close_handle(result.get_int64(8))
      result.get_uint(16)
    end

    # Re-open and recheck both the image and creation time before each action.
    # An unrelated process may have acquired the PID during the grace period.
    def close(path, targets, force:)
      buffer = FFI::MemoryPointer.new(:uint16, 32_768)
      targets.each do |pid, started|
        next if pid == Process.pid
        inspect_process(pid, buffer, force: force) do |handle, image, created|
          next unless created == started && image.casecmp?(path)
          if force
            raise Problem, 'Windows could not stop the program' if WindowsProcesses.terminate(handle, 1).zero?
          else
            request_close(pid)
          end
        end
      end
    end

    private

    def process_ids
      count = 1024
      used = FFI::MemoryPointer.new(:uint)
      loop do
        buffer = FFI::MemoryPointer.new(:uint, count)
        raise Problem, 'Cannot read Windows processes' if WindowsProcesses.pids(buffer, buffer.size, used).zero?
        return buffer.read_array_of_uint(used.read_uint / 4) if used.read_uint < buffer.size
        count *= 2
      end
    end

    def inspect_process(pid, buffer, force: false)
      handle = WindowsProcesses.open_process(force ? QUERY | TERMINATE : QUERY, 0, pid)
      if handle.zero?
        error = FFI::LastError.winapi_error
        # A PID can already be gone by the time the grace period expires.
        raise Problem, "Cannot stop program (Windows #{error})" if force && error != 87
        return
      end
      size = FFI::MemoryPointer.new(:uint)
      size.write_uint(buffer.size / 2)
      return if WindowsProcesses.image_name(handle, 0, buffer, size).zero?
      image = buffer.read_bytes(size.read_uint * 2).force_encoding('UTF-16LE').encode('UTF-8', invalid: :replace)
      times = FFI::MemoryPointer.new(:uint64, 4)
      return if WindowsProcesses.process_times(handle, times, times + 8, times + 16, times + 24).zero?
      yield handle, image, times.read_uint64
    ensure
      WindowsProcesses.close_handle(handle) if handle && !handle.zero?
    end

    def request_close(pid)
      owner = FFI::MemoryPointer.new(:uint)
      WindowsProcesses.windows(lambda do |window, _|
        if WindowsProcesses.owner(window, owner).positive? && owner.read_uint == pid
          WindowsProcesses.post(window, WM_CLOSE, 0, 0)
        end
        1
      end, 0)
    end

    def wide(value)
      FFI::MemoryPointer.from_string((value + "\0").encode('UTF-16LE').b)
    end
  end
end
