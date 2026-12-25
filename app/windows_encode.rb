# frozen_string_literal: true

require 'ffi'

module RipStation
  # Run in a separate, short-lived Ruby process. Join the job before spawning
  # FFmpeg so even the first AviSynth allocation is covered. The new job's
  # handle is private to this process. Killing the helper on cancel or timeout
  # closes that handle and stops its child without affecting other encodes.
  module WindowsEncode
    extend FFI::Library
    ffi_lib 'kernel32'
    attach_function :create_job, :CreateJobObjectW, %i[pointer pointer], :intptr_t
    attach_function :set_job, :SetInformationJobObject, %i[intptr_t uint pointer uint], :int
    attach_function :assign, :AssignProcessToJobObject, %i[intptr_t intptr_t], :int
    attach_function :open_process, :OpenProcess, %i[uint int uint], :intptr_t
    attach_function :close_handle, :CloseHandle, [:intptr_t], :int
    attach_function :counters, :K32GetProcessMemoryInfo, %i[intptr_t pointer uint], :int
    attach_function :performance, :K32GetPerformanceInfo, %i[pointer uint], :int

    KILL_ON_CLOSE = 0x2000
    PROCESS_MEMORY = 0x100
    EXTENDED_LIMIT_INFORMATION = 9
    INTERVAL = 5
    module_function

    def guard(gb)
      # JOBOBJECT_EXTENDED_LIMIT_INFORMATION for the Windows x64 runtime.
      limits = FFI::MemoryPointer.new(:char, 144)
      limits.put_uint(16, KILL_ON_CLOSE | (gb.positive? ? PROCESS_MEMORY : 0))
      limits.put_uint64(112, gb * 1024**3)
      handle = create_job(nil, nil)
      if handle.zero? || set_job(handle, EXTENDED_LIMIT_INFORMATION, limits, limits.size).zero? || assign(handle, -1).zero?
        abort "Cannot apply Windows encoder job limits (Windows #{FFI::LastError.winapi_error})"
      end
      # Keep the non-inheritable handle open until this helper exits.
    end

    def mib(bytes)
      bytes ? "#{(bytes / 1048576.0).round} MiB" : 'unavailable'
    end

    def sample(pid, process, gpu)
      # PROCESS_MEMORY_COUNTERS_EX and PERFORMANCE_INFORMATION on x64.
      mem = FFI::MemoryPointer.new(:char, 80)
      mem.write_uint(mem.size)
      private_bytes = mem.get_uint64(72) if process.nonzero? && counters(process, mem, mem.size).positive?
      info = FFI::MemoryPointer.new(:char, 104)
      if performance(info, info.size).positive?
        page = info.get_uint64(80)
        available = page * info.get_uint64(40)
        commit = page * (info.get_uint64(16) - info.get_uint64(8))
      end
      dedicated, shared = gpu&.process_memory(pid)
      warn "[info] FFmpeg PID #{pid} · Private commit #{mib(private_bytes)} · Available RAM #{mib(available)} · " \
           "Available virtual memory (system commit) #{mib(commit)} · GPU dedicated #{mib(dedicated)} · GPU shared #{mib(shared)}"
    rescue StandardError => e
      warn "[info] Memory counters unavailable (#{e.class})"
    end

    def run(gb, argv)
      guard(gb)
      warn "[info] Windows process memory limit · #{gb.zero? ? 'Unlimited' : "#{gb} GB"}"
      begin
        require_relative 'windows_gpu'
        gpu = WindowsGpu.new
      rescue LoadError
        gpu = nil
      end
      pid = Process.spawn(*argv, in: File::NULL)
      child = Process.detach(pid)
      process = open_process(0x1000, 0, pid) # PROCESS_QUERY_LIMITED_INFORMATION
      loop do
        sample(pid, process, gpu)
        break if child.join(INTERVAL)
      end
      child.value.exitstatus || 1
    ensure
      close_handle(process) if process&.nonzero?
      gpu&.close
    end
  end
end

exit RipStation::WindowsEncode.run(Integer(ARGV.shift), ARGV) if $PROGRAM_NAME == __FILE__
