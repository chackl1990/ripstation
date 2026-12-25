# frozen_string_literal: true

require 'ffi'

module RipStation
  # The x64 DXGI adapter identifier (LUID) is also present in Windows' GPU
  # performance counters. A process, a monitor or a video engine is not a GPU.
  class WindowsGpu
    # DXGI's remote flag is reserved and may be clear even for an RDP
    # display. Ask Windows whether this adapter can actually render.
    module AdapterType
      extend FFI::Library
      ffi_lib 'gdi32'
      attach_function :open, :D3DKMTOpenAdapterFromLuid, [:pointer], :int
      attach_function :query, :D3DKMTQueryAdapterInfo, [:pointer], :int
      attach_function :close, :D3DKMTCloseAdapter, [:pointer], :int
      ADAPTER_TYPE = 15 # KMTQAITYPE_ADAPTERTYPE
      RENDER = 1
      SOFTWARE = 4
      INDIRECT_DISPLAY = 64

      class Adapter < FFI::Struct
        layout :luid, :uint64, :handle, :uint
      end

      class Query < FFI::Struct
        layout :handle, :uint, :type, :uint, :data, :pointer, :size, :uint
      end

      def self.render_device?(flags)
        flags.anybits?(RENDER) && flags.nobits?(SOFTWARE | INDIRECT_DISPLAY)
      end

      def self.hardware?(luid)
        adapter = Adapter.new
        adapter[:luid] = luid
        # Keep the DXGI result if the driver does not support this query.
        return true unless open(adapter.pointer).zero?
        begin
          info = Query.new
          flags = FFI::MemoryPointer.new(:uint)
          info[:handle] = adapter[:handle]
          info[:type] = ADAPTER_TYPE
          info[:data] = flags
          info[:size] = flags.size
          return true unless query(info.pointer).zero?
          render_device?(flags.read_uint)
        ensure
          close(adapter.pointer + Adapter.offset_of(:handle))
        end
      end
    end

    module DXGI
      extend FFI::Library
      ffi_lib 'dxgi'
      attach_function :create, :CreateDXGIFactory1, %i[pointer pointer], :int
      FACTORY1 = ['78ae0a776ff2ba4da829253c83d1b387'].pack('H*').freeze

      class Description < FFI::Struct
        layout :name, [:uint16, 128], :vendor, :uint, :device, :uint, :subsystem, :uint, :revision, :uint,
               :video, :size_t, :system, :size_t, :shared, :size_t, :luid, :uint64, :flags, :uint
      end

      def self.invoke(object, slot, types = [], *args)
        address = object.read_pointer.get_pointer(slot * FFI::Pointer.size)
        FFI::Function.new(:int, [:pointer, *types], address).call(object, *args)
      end

      def self.adapters
        out = FFI::MemoryPointer.new(:pointer)
        return unless create(FFI::MemoryPointer.from_string(FACTORY1), out).zero?
        factory = out.read_pointer
        adapters = {}
        32.times do |index|
          break unless invoke(factory, 12, %i[uint pointer], index, out).zero? # EnumAdapters1
          adapter = out.read_pointer
          begin
            desc = Description.new
            next unless invoke(adapter, 10, [:pointer], desc.pointer).zero? # GetDesc1
            next if desc[:flags].anybits?(3) # remote or software
            next unless AdapterType.hardware?(desc[:luid])
            name = desc.pointer.read_bytes(256).force_encoding('UTF-16LE').encode('UTF-8', invalid: :replace)
            adapters[desc[:luid]] = name.partition("\0").first.strip
          ensure
            invoke(adapter, 2) # IUnknown::Release
          end
        end
        adapters
      ensure
        invoke(factory, 2) if factory
      end
    end

    module PDH
      extend FFI::Library
      ffi_lib 'pdh'
      attach_function :open, :PdhOpenQueryW, %i[pointer size_t pointer], :uint
      attach_function :add, :PdhAddEnglishCounterW, %i[pointer pointer size_t pointer], :uint
      attach_function :collect, :PdhCollectQueryData, [:pointer], :uint, blocking: true
      attach_function :values, :PdhGetFormattedCounterArrayW, %i[pointer uint pointer pointer pointer], :uint, blocking: true
      attach_function :close, :PdhCloseQuery, [:pointer], :uint
      MORE_DATA = 0x800007d2
      DOUBLE = 0x200

      class Item < FFI::Struct
        layout :name, :pointer, :status, :uint, :value, :double
      end
    end

    def adapters
      # Refresh after remote sessions and driver changes without opening
      # every adapter on each two-second counter sample.
      now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      if !@next_scan || now >= @next_scan
        @adapters = DXGI.adapters
        @next_scan = now + 30
      end
      @adapters
    end

    def engines
      unless @query
        result = FFI::MemoryPointer.new(:pointer)
        return unless PDH.open(nil, 0, result).zero?
        @query = result.read_pointer
        path = FFI::MemoryPointer.from_string("\\GPU Engine(*)\\Utilization Percentage\0".encode('UTF-16LE').b)
        unless PDH.add(@query, path, 0, result).zero?
          close
          return
        end
        @counter = result.read_pointer
      end
      return unless PDH.collect(@query).zero?
      counter_values(@counter)
    end

    # A separate query in the encoding helper. Match the complete PID field
    # and sum across adapters, keeping dedicated and shared bytes separate.
    def process_memory(pid)
      unless @memory
        handle = FFI::MemoryPointer.new(:pointer)
        return unless PDH.open(nil, 0, handle).zero?
        @query = handle.read_pointer
        @memory = %w[Dedicated Shared].map do |kind|
          text = "\\GPU Process Memory(*)\\#{kind} Usage\0".encode('UTF-16LE').b
          handle.read_pointer if PDH.add(@query, FFI::MemoryPointer.from_string(text), 0, handle).zero?
        end
      end
      return unless PDH.collect(@query).zero?
      @memory.map do |counter|
        next unless counter
        values = counter_values(counter)&.select { |name, value| name.start_with?("pid_#{pid}_") && value.finite? && value >= 0 }
        values.sum(&:last) if values&.any?
      end
    end

    def counter_values(counter)
      size = FFI::MemoryPointer.new(:uint)
      count = FFI::MemoryPointer.new(:uint)
      return unless PDH.values(counter, PDH::DOUBLE, size, count, nil) == PDH::MORE_DATA
      return unless size.read_uint.between?(PDH::Item.size, 32 * 1024 * 1024)
      data = FFI::MemoryPointer.new(:char, size.read_uint)
      return unless PDH.values(counter, PDH::DOUBLE, size, count, data).zero?
      return if count.read_uint * PDH::Item.size > data.size
      count.read_uint.times.filter_map do |i|
        item = PDH::Item.new(data + i * PDH::Item.size)
        next unless item[:status] <= 1 # valid or new data
        offset = item[:name].address - data.address
        next unless offset.between?(0, data.size - 2)
        name = data.get_bytes(offset, [data.size - offset, 512].min).force_encoding('UTF-16LE')
        [name.encode('UTF-8', invalid: :replace).split("\0", 2).first, item[:value]]
      end
    end

    def close
      PDH.close(@query) if @query
      @query = @counter = @memory = nil
    end
  end
end
