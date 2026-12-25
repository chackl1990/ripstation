# frozen_string_literal: true

module RipStation
  # One set of Windows counters per station, shared by every browser.
  class SystemUsage
    def initialize(source, gpu: nil)
      @source = source
      @gpu = gpu
    end

    def close
      @gpu&.close
    end

    def sample
      cpu = cpu_percent(@source.cpu_times)
      total, available = @source.physical_memory
      result = { cpu_percent: cpu, ram_percent: nil }
      if total&.positive? && available&.between?(0, total)
        used = total - available
        result.merge!(ram_percent: (100.0 * used / total).round, ram_used: used, ram_total: total)
      end
      result[:gpus] = gpu_usage if @gpu
      result
    end

    private

    def gpu_usage
      adapters = @gpu.adapters
      loads = gpu_loads
      # Only use unnamed counters if DXGI itself failed. An empty inventory
      # means Windows found no hardware, even if virtual counters exist.
      return loads.sort.map.with_index { |(_, value), i| { name: "GPU #{i}", percent: value } } unless adapters

      adapters.filter_map do |luid, name|
        # Fallback for Microsoft display drivers that omit adapter capabilities.
        next if name.match?(/\AMicrosoft[ -]+(?:Remote[ -]*Display[ -]*Adapter|Basic (?:Render Driver|Display Adapter))\z/i)
        { name: name, percent: loads[luid] }
      end
    rescue StandardError
      [] # GPU enumeration must not stop CPU and RAM sampling.
    end

    # Sum processes sharing an engine. A phys_N suffix identifies a set
    # of engines, not another DXGI adapter. Show the busiest engine per LUID.
    def gpu_loads
      totals = Hash.new(0.0)
      Array(@gpu.engines).each do |name, value|
        next unless value&.finite? && value >= 0
        match = name&.match(/luid_0x([0-9a-f]+)_0x([0-9a-f]+)_phys_(\d+)_eng_(\d+)_/i)
        next unless match
        luid = (match[1].hex << 32) | match[2].hex
        totals[[luid, match[3], match[4]]] += value
      end
      totals.each_with_object({}) do |((luid, _, _), value), loads|
        loads[luid] = [loads.fetch(luid, 0), value.round.clamp(0, 100)].max
      end
    rescue StandardError
      {} # Retain known cards with unavailable readings.
    end

    def cpu_percent(times)
      previous, @previous = @previous, times
      return unless previous && times

      # GetSystemTimes includes idle time in the kernel counter.
      idle, kernel, user = times.zip(previous).map { |now, before| now - before }
      total = kernel + user
      return if kernel.negative? || user.negative? || total.zero? || !idle.between?(0, total)
      (100.0 * (total - idle) / total).round
    end
  end
end
