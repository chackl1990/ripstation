# frozen_string_literal: true

require 'ffi'

module RipStation
  # A separate process keeps a blocked device or SMB call within the same
  # cancellation and stall watchdog as the other readers. Only the parent
  # can confirm a checkpoint, retry a section or publish a finished ISO.
  module WindowsIsoReader
    extend FFI::Library
    ffi_lib 'kernel32'
    attach_function :open_file, :CreateFileW, %i[pointer uint uint pointer uint uint pointer], :intptr_t
    attach_function :close_handle, :CloseHandle, [:intptr_t], :int
    attach_function :seek, :SetFilePointerEx, %i[intptr_t int64 pointer uint], :int
    attach_function :read_file, :ReadFile, %i[intptr_t pointer uint pointer pointer], :int
    attach_function :write_file, :WriteFile, %i[intptr_t pointer uint pointer pointer], :int
    attach_function :flush, :FlushFileBuffers, [:intptr_t], :int
    attach_function :allocate_pages, :VirtualAlloc, %i[pointer size_t uint uint], :pointer
    attach_function :free_pages, :VirtualFree, %i[pointer size_t uint], :int

    SECTOR = 2048
    BLOCK = 1024 * 1024
    GENERIC_READ = 0x80000000
    GENERIC_WRITE = 0x40000000
    OPEN_EXISTING = 3
    class SourceError < StandardError; end
    class NotReady < SourceError; end
    module_function

    def handle(path, source, offset)
      name = FFI::MemoryPointer.from_string((path.tr('/', '\\') + "\0").encode('UTF-16LE').b)
      # Volume handles need FILE_SHARE_READ | FILE_SHARE_WRITE. Only the
      # already reserved destination file is opened for writing.
      file = open_file(name, source ? GENERIC_READ : GENERIC_WRITE, source ? 3 : 1, nil, OPEN_EXISTING, 0, nil)
      if file == -1
        code = FFI::LastError.winapi_error
        raise IOError, "Cannot open ISO destination (Windows #{code})" unless source
        raise(offset.zero? ? NotReady : SourceError, "Cannot open disc (Windows #{code})")
      end
      begin
        if seek(file, offset, nil, 0).zero?
          code = FFI::LastError.winapi_error
          raise(source ? SourceError : IOError, "Cannot seek #{source ? 'disc' : 'ISO'} to byte #{offset} (Windows #{code})")
        end
        yield file
      ensure
        close_handle(file)
      end
    end

    def read_block(input, buffer, length, count, position)
      if read_file(input, buffer, length, count, nil).zero?
        code = FFI::LastError.winapi_error
        busy = position.zero? && [21, 32, 33, 170, 1110, 1112, 1167].include?(code)
        raise(busy ? NotReady : SourceError, "Disc read failed at sector #{position / SECTOR} (Windows #{code})")
      end
      bytes = count.read_uint
      raise SourceError, "Incomplete disc sector at byte #{position}" unless (bytes % SECTOR).zero?
      bytes
    end

    def copy(source, destination, offset, length)
      unless offset >= 0 && length.positive? && (offset % SECTOR).zero? && (length % SECTOR).zero?
        raise ArgumentError, 'Invalid ISO sector range'
      end
      raise ArgumentError, 'Invalid ISO work file' unless destination.match?(/\.iso\.[0-9a-f]{12}\.partial\z/i)

      # VirtualAlloc returns a page-aligned buffer for direct volume I/O.
      buffer = allocate_pages(nil, BLOCK, 0x3000, 4)
      raise IOError, 'Cannot allocate ISO buffer' if buffer.null?
      count = FFI::MemoryPointer.new(:uint)
      copied = 0
      handle(source, true, offset) do |input|
        handle(destination, false, offset) do |output|
          while copied < length
            bytes = read_block(input, buffer, [length - copied, BLOCK].min, count, offset + copied)
            break if bytes.zero? # Only a successful zero-byte read is a clean EOF.
            if write_file(output, buffer, bytes, count, nil).zero?
              raise IOError, "ISO write failed at byte #{offset + copied} (Windows #{FFI::LastError.winapi_error})"
            end
            raise IOError, "Short ISO write at byte #{offset + copied}" unless count.read_uint == bytes
            copied += bytes
            yield copied
          end
          raise IOError, "ISO flush failed (Windows #{FFI::LastError.winapi_error})" if flush(output).zero?
        end
      end
      copied
    ensure
      free_pages(buffer, 0, 0x8000) if buffer && !buffer.null?
    end
  end
end

if $PROGRAM_NAME == __FILE__
  $stdout.sync = true
  begin
    source, destination, offset, length = ARGV
    length = Integer(length, 10)
    copied = RipStation::WindowsIsoReader.copy(source, destination, Integer(offset, 10), length) do |bytes|
      puts "#{bytes} bytes written"
    end
    puts "#{copied} bytes #{copied == length ? 'complete' : 'eof'}"
  rescue RipStation::WindowsIsoReader::NotReady => e
    warn e.message
    exit 3
  rescue RipStation::WindowsIsoReader::SourceError => e
    warn e.message
    exit 2
  rescue IOError, ArgumentError => e
    abort e.message
  end
end
