# frozen_string_literal: true

require 'ipaddr'
require 'resolv'

module RipStation
  # A list consists of literals, networks, inclusive ranges and DNS names.
  # Keep ranges as endpoints, even for large IPv6 networks.
  class AddressRules
    ERROR = 'Enter an IP, CIDR network, inclusive IP range or DNS name.'
    LABEL = /\A[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?\z/i

    def self.parse(value)
      raise Problem, ERROR unless value.is_a?(String)
      value = value.strip.downcase
      raise Problem, ERROR unless value.size.between?(1, 253)
      if value.include?('/')
        raise Problem, ERROR unless value.match?(%r{\A[\da-f.:]+/\d{1,3}\z})
        ip = IPAddr.new(value)
        ["#{ip}/#{ip.prefix}", ip.to_range]
      elsif value.match?(/\A[\da-f.:]+-[\da-f.:]+\z/) && value.match?(/[.:]/) &&
            value.split('-').all? { |part| part.match?(/\A[\d.]+\z/) || part.include?(':') }
        first, last = value.split('-').map { |part| IPAddr.new(part).native }
        raise Problem, ERROR unless first.family == last.family && first <= last
        ["#{first}-#{last}", first..last]
      elsif value.match?(/\A[\d.]+\z/) || value.include?(':')
        raise Problem, ERROR unless value.match?(/\A[\da-f.:]+\z/)
        ip = IPAddr.new(value).native
        [ip.to_s, ip..ip]
      else
        name = value.delete_suffix('.')
        raise Problem, ERROR if name.empty? || !name.split('.', -1).all? { |part| part.match?(LABEL) }
        [name, nil]
      end
    rescue IPAddr::Error
      raise Problem, ERROR
    end

    def self.normalize(text)
      raise Problem, ERROR if text.bytesize > 4096
      text.strip.split(',', -1).map { |value| parse(value).first }.uniq.join(', ')
    end

    class DNS
      def initialize
        @entries = {}
        @mutex = Mutex.new
      end

      def addresses(name)
        entry = @mutex.synchronize { @entries[name] ||= { lock: Mutex.new, expires: 0 } }
        entry[:lock].synchronize do
          if now >= entry[:expires]
            records = lookup(name)
            entry[:ips] = records.map { |r| IPAddr.new(r.address.to_s).native }.uniq
            entry[:expires] = now + [60, records.map(&:ttl).min.to_i].max
          end
          entry[:ips]
        end
      end

      private

      def now = Process.clock_gettime(Process::CLOCK_MONOTONIC)

      def lookup(name)
        Resolv::DNS.open do |dns|
          dns.timeouts = [2]
          [Resolv::DNS::Resource::IN::A, Resolv::DNS::Resource::IN::AAAA].flat_map do |type|
            dns.getresources(name, type)
          end
        end
      rescue Resolv::ResolvError, SocketError, IOError, SystemCallError
        []
      end
    end

    def initialize(entries = [], dns: DNS.new)
      @dns = dns
      @ranges, @names = [], []
      entries.each do |value|
        name, range = AddressRules.parse(value)
        range ? @ranges << range : @names << name
      end
    end

    def include?(address)
      return false if @ranges.empty? && @names.empty?
      ip = IPAddr.new(address).native
      @ranges.any? { |r| r.begin.family == ip.family && r.cover?(ip) } ||
        @names.any? { |name| @dns.addresses(name).include?(ip) }
    end
  end
end
