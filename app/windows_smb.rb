# frozen_string_literal: true

require 'ffi'

module RipStation
  # Calls execute in the signed-in station account. No passwords in child
  # environments, command lines, drive mappings or RipStation files.
  module WindowsSmb
    extend FFI::Library
    ACCESS_DENIED = [5, 65, 86, 1244, 1326, 1327, 1328, 1329, 1330, 1331, 1385, 1907, 1909, 2202].freeze

    class Resource < FFI::Struct
      layout :scope, :uint, :type, :uint, :display, :uint, :usage, :uint,
             :local, :pointer, :remote, :pointer, :comment, :pointer, :provider, :pointer
    end

    class Credential < FFI::Struct
      layout :flags, :uint, :type, :uint, :target, :pointer, :comment, :pointer, :last_written, :uint64,
             :size, :uint, :blob, :pointer, :persist, :uint, :count, :uint, :attributes, :pointer,
             :alias, :pointer, :user, :pointer
    end

    class Share < FFI::Struct
      layout :name, :pointer, :type, :uint, :remark, :pointer
    end

    # WIN32_FIND_DATAW includes both type and size in the directory response.
    # Avoid an extra round trip to a NAS for every child.
    class FindData < FFI::Struct
      layout :attributes, :uint, :times, [:uint, 6], :size_high, :uint, :size_low, :uint,
             :reserved, [:uint, 2], :name, [:uint16, 260], :short_name, [:uint16, 14]
    end

    ffi_lib 'mpr'
    attach_function :connect_share, :WNetAddConnection2W, %i[pointer pointer pointer uint], :uint, blocking: true
    attach_function :mapped_share, :WNetGetConnectionW, %i[pointer pointer pointer], :uint, blocking: true
    ffi_lib 'advapi32'
    attach_function :write_credential, :CredWriteW, %i[pointer uint], :int, blocking: true
    ffi_lib 'netapi32'
    attach_function :enum_shares, :NetShareEnum, %i[pointer uint pointer uint pointer pointer pointer], :uint, blocking: true
    attach_function :free_buffer, :NetApiBufferFree, [:pointer], :uint
    ffi_lib 'kernel32'
    attach_function :free_space, :GetDiskFreeSpaceExW, %i[pointer pointer pointer pointer], :int, blocking: true
    attach_function :drive_type, :GetDriveTypeW, [:pointer], :uint, blocking: true
    attach_function :attributes, :GetFileAttributesW, [:pointer], :uint, blocking: true
    attach_function :find_first, :FindFirstFileW, %i[pointer pointer], :intptr_t, blocking: true
    attach_function :find_next, :FindNextFileW, %i[intptr_t pointer], :int, blocking: true
    attach_function :find_close, :FindClose, [:intptr_t], :int
    attach_function :open_path, :CreateFileW, %i[pointer uint uint pointer uint uint pointer], :intptr_t, blocking: true
    attach_function :final_path, :GetFinalPathNameByHandleW, %i[intptr_t pointer uint uint], :uint, blocking: true
    attach_function :close_handle, :CloseHandle, [:intptr_t], :int

    module_function

    def wide(value)
      FFI::MemoryPointer.from_string((value + "\0").encode('UTF-16LE').b)
    end

    def read_wide(ptr)
      length = 0
      length += 2 until ptr.get_uint16(length).zero?
      ptr.read_bytes(length).force_encoding('UTF-16LE').encode('UTF-8')
    end

    def connect(target, user, password, remember)
      host, share = target[2..].split('\\')
      resource = Resource.new
      resource[:remote] = wide("\\\\#{host}\\#{share || 'IPC$'}")
      encoded = password.encode('UTF-16LE').b
      secret = FFI::MemoryPointer.new(:char, encoded.bytesize + 2)
      secret.put_bytes(0, encoded)
      account = wide(user)
      # CONNECT_TEMPORARY, no drive letter. Never disconnect a conflicting session.
      code = connect_share(resource, secret, account, 4)
      check(code, target)
      return unless remember

      cred = Credential.new
      cred[:type] = 2    # CRED_TYPE_DOMAIN_PASSWORD
      cred[:target] = wide(host)
      cred[:user] = account
      cred[:size] = encoded.bytesize
      cred[:blob] = secret
      cred[:persist] = 2 # CRED_PERSIST_LOCAL_MACHINE, current user only
      if write_credential(cred, 0).zero?
        raise Problem, "Connected temporarily. Windows could not save the credentials (#{FFI::LastError.winapi_error})."
      end
    ensure
      secret&.clear
      encoded&.clear
    end

    def check(code, target)
      case code
      when 0 then return
      when 1219
        raise Problem, 'Windows 1219 · Another account is connected to this server. Close that connection in Windows first. RipStation left it open.'
      when *ACCESS_DENIED
        raise SmbLoginRequired.new(target, "Access denied (Windows #{code}). Check the account and share permissions.")
      when 53, 67, 1231, 1232, 2310, 2351
        raise Problem, "Server or share unavailable (Windows #{code}). Check the name or enter the full UNC path."
      else
        raise Problem, "Windows could not connect to this share (#{code})."
      end
    end

    def shares(target)
      buffer = FFI::MemoryPointer.new(:pointer)
      count = FFI::MemoryPointer.new(:uint)
      total = FFI::MemoryPointer.new(:uint)
      code = enum_shares(wide(target), 1, buffer, 0xffffffff, count, total, nil)
      ptr = buffer.read_pointer
      check(code, target)
      count.read_uint.times.filter_map do |i|
        row = Share.new(ptr + i * Share.size)
        next unless (row[:type] & 0xffff).zero?
        name = read_wide(row[:name])
        name unless name.end_with?('$')
      end
    ensure
      free_buffer(ptr) if ptr && !ptr.null?
    end

    def available_bytes(path)
      size = FFI::MemoryPointer.new(:uint64)
      size.read_uint64 unless free_space(wide(path.tr('/', '\\').delete_suffix('\\') + '\\'), size, nil, nil).zero?
    end

    def roots
      ('A'..'Z').filter_map do |letter|
        root = "#{letter}:\\"
        root if [2, 3, 4, 6].include?(drive_type(wide(root)))
      end
    end

    def mapped(path)
      return path unless path.match?(/\A[A-Za-z]:\\/) && drive_type(wide(path[0, 3])) == 4
      buffer = FFI::MemoryPointer.new(:uint16, 32_768)
      size = FFI::MemoryPointer.new(:uint).write_uint(32_768)
      code = mapped_share(wide(path[0, 2]), buffer, size)
      raise Problem, 'Mapped drive unavailable. Enter the full UNC path.' unless code.zero?
      read_wide(buffer).delete_suffix('\\') + path[2..]
    end

    def path_error(path)
      FFI::LastError.winapi_error if attributes(wide(path)) == 0xffffffff
    end

    def check_access(code, target)
      check(code, target) if code == 1219 || ACCESS_DENIED.include?(code)
    end

    def directory?(path) = File.stat(path).directory?

    def each_entry(path)
      entries = {}
      # On a thread switch FFI can lose GetLastError before Ruby sees it.
      # Recheck the names with Ruby's directory reader in that case, so
      # neither a partial listing nor a failed open is mistaken for success.
      complete = find_entries(path, entries)
      names = complete ? entries.each_key : Dir.each_child(path)
      names.each do |name|
        folder, bytes = entries.fetch(name) do
          info = File.stat(File.join(path, name))
          [info.directory?, info.size]
        end
        yield name, folder, bytes
      end
    end

    def find_entries(path, entries)
      data = FindData.new
      handle = find_first(wide(path.delete_suffix('\\') + '\\*'), data.pointer)
      if handle == -1
        code = FFI::LastError.winapi_error
        return false if code.zero?
        return true if [2, 18].include?(code) # Empty directory
        listing_error(code)
      end
      name_ptr = data.pointer + FindData.offset_of(:name)
      loop do
        name = read_wide(name_ptr)
        unless name == '.' || name == '..'
          entries[name] = [data[:attributes].anybits?(0x10), (data[:size_high] << 32) | data[:size_low]]
        end
        break if find_next(handle, data.pointer).zero?
      end
      code = FFI::LastError.winapi_error
      return false if code.zero?
      listing_error(code) unless code == 18 # ERROR_NO_MORE_FILES
      true
    ensure
      find_close(handle) if handle && handle != -1
    end

    def listing_error(code)
      reason = case code
               when 2, 3, 267 then 'File or folder not found'
               when 5 then 'Access denied'
               when 53, 64, 67 then 'Network share unavailable'
               when 206 then 'Path too long'
               else 'Cannot read this location'
               end
      raise IsoImages::PathError.new(code, "#{reason} (Windows #{code}).")
    end

    # Check the final target too. A drive letter or junction can hide a UNC path.
    def local_drive?(path)
      path.match?(/\A[A-Za-z]:\\/) && [2, 3, 6].include?(drive_type(wide(path[0, 3])))
    end

    def require_local!(path)
      error = 'Choose a local program on the station PC. Network paths and mapped drives are unavailable.'
      raise Problem, error unless local_drive?(path)
      handle = open_path(wide(path), 0, 7, nil, 3, 0x02000000, nil)
      raise Problem, 'Cannot open the local path on the station PC.' if handle == -1
      buffer = FFI::MemoryPointer.new(:uint16, 32_768)
      length = final_path(handle, buffer, 32_768, 0)
      raise Problem, error unless length.between?(1, 32_767) && local_drive?(read_wide(buffer).delete_prefix('\\\\?\\'))
    ensure
      close_handle(handle) if handle && handle != -1
    end
  end
end
