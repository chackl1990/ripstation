# frozen_string_literal: true

require 'openssl'
require 'securerandom'
require 'tempfile'
require_relative 'address_rules'

module RipStation
  # Passwords and remembered sessions stay outside Settings and Backup.
  class Admin
    COOKIE = 'ripstation_session'
    ITERATIONS = 600_000
    LIFETIME = 12 * 3600
    REMEMBER_DAYS = 90
    REMEMBER_LIFETIME = REMEMBER_DAYS * 86_400
    RENEW_INTERVAL = 3600 # Avoid rewriting session data on every dashboard poll.
    MAX_FAILURES = 5
    HARD = 'hard'
    FAILURE_DELAY = 5
    class Rejected < Problem; end

    def initialize(home)
      @path = File.join(home, 'config', 'admin.json')
      @sessions_path = File.join(home, 'config', 'sessions.json')
      @lock = Mutex.new
      @sessions = {}
      @remembered = {}
      @dns = AddressRules::DNS.new
      @whitelist = AddressRules.new
      @attempts_path = File.join(home, 'config', 'login-attempts.json')
      @failures = File.exist?(@attempts_path) ? JSON.parse(File.binread(@attempts_path)) : {}
      unless @failures.is_a?(Hash) && @failures.values.all? { |n| n == HARD || (n.is_a?(Integer) && n.between?(1, MAX_FAILURES)) }
        raise Problem, 'Invalid config/login-attempts.json'
      end
      compile_locks
    end

    def setup?
      !File.exist?(@path)
    end

    def authenticated?(token)
      return false unless token&.match?(/\A[0-9a-f]{64}\z/)
      @lock.synchronize do
        refresh
        return false unless @record
        return true if @sessions.fetch(token, 0) > clock

        key = session_key(token)
        expires = @remembered[key]
        now = timestamp
        return false unless expires && expires > now
        if expires <= now + REMEMBER_LIFETIME - RENEW_INTERVAL
          persist(@remembered.merge(key => now + REMEMBER_LIFETIME))
          yield if block_given?
        end
        true
      end
    end

    def logout(token)
      @lock.synchronize do
        refresh
        @sessions.delete(token)
        return unless @record && token
        key = session_key(token)
        persist(@remembered.except(key)) if @remembered.key?(key)
      end
    end

    def whitelist=(entries)
      @whitelist = AddressRules.new(entries, dns: @dns)
    end

    def blocked
      @lock.synchronize do
        @failures.sort.filter_map do |rule, n|
          { rule: rule, lock: n == HARD ? 'hard' : 'soft' } if n == MAX_FAILURES || n == HARD
        end
      end
    end

    def hard_locked?(peer)
      @hard.include?(peer) && !@whitelist.include?(peer)
    end

    # The login log and password checks must agree even when a network, range
    # or DNS rule covers the client and no single-address rule exists.
    def access_rule(peer)
      return 'whitelist' if @whitelist.include?(peer)
      return HARD if @hard.include?(peer)
      'soft' if @soft.include?(peer)
    end

    def block(rule, mode)
      rule, range = AddressRules.parse(rule)
      raise Problem, 'Choose soft or hard lock' unless %w[soft hard].include?(mode)
      if range && range.begin == range.end && @whitelist.include?(range.begin.to_s)
        raise Problem, 'Whitelisted addresses cannot be blocked'
      end
      @lock.synchronize { save_attempts(@failures.merge(rule => mode == HARD ? HARD : MAX_FAILURES)) }
    end

    def unblock(rule)
      @lock.synchronize do
        raise Problem, 'Select a blocked address' unless [MAX_FAILURES, HARD].include?(@failures[rule])
        save_attempts(@failures.except(rule))
      end
    end

    def login(password, setup:, local:, peer:, remember: false)
      started = clock
      valid = password.is_a?(String) && password.bytesize.between?(1, 1024)
      raise Problem, 'Invalid stay signed in option' unless [true, false].include?(remember)
      @lock.synchronize do
        refresh
        if setup
          raise Problem, 'Set the first password on the station PC' unless local
          raise Problem, 'An admin password already exists. Sign in.' if @record
          raise Problem, 'Invalid password' unless valid
          raise Problem, 'Use at least 12 characters' if password.strip.length < 12
          salt = SecureRandom.hex(16)
          data = JSON.generate(algorithm: 'PBKDF2-HMAC-SHA256', iterations: ITERATIONS,
                               salt: salt, hash: derive(password, salt))
          File.delete(@sessions_path) if File.file?(@sessions_path)
          File.open(@path, File::WRONLY | File::CREAT | File::EXCL, 0o600) { |file| file.write(data) }
          refresh
        else
          raise Problem, 'Set an admin password on the station PC first' unless @record
          rule = access_rule(peer)
          blocked = rule == HARD || rule == 'soft'
          failures = @failures.fetch(peer, 0)
          if blocked || !valid || !verify(password)
            save_attempts(@failures.merge(peer => failures + 1)) unless rule
            raise Rejected, 'Incorrect admin password'
          end
          save_attempts(@failures.except(peer)) if failures.is_a?(Integer) && failures.between?(1, MAX_FAILURES - 1)
        end
        @sessions.delete_if { |_, expiry| expiry <= clock }
        token = SecureRandom.hex(32)
        if remember
          persist(@remembered.merge(session_key(token) => timestamp + REMEMBER_LIFETIME))
        else
          @sessions[token] = clock + LIFETIME
        end
        token
      end
    rescue Rejected
      # Use the same response deadline for a bad password and a blocked IP.
      # Never sleep while holding the session lock.
      remaining = started + FAILURE_DELAY - clock
      sleep(remaining) if remaining.positive?
      raise
    end

    private

    def clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    def timestamp = Time.now.to_i

    def refresh
      data = File.binread(@path) if File.exist?(@path)
      return if data == @record
      @record = data
      @sessions.clear
      @remembered = data ? read_sessions : {}
    end

    # Bind the verifier to this password record, including its random salt.
    # Resetting the password invalidates even a restored copy of sessions.json.
    def session_key(token)
      OpenSSL::HMAC.hexdigest('SHA256', @record, token)
    end

    def read_sessions
      entries = JSON.parse(File.binread(@sessions_path))
      return {} unless entries.is_a?(Hash)
      now = timestamp
      entries.select do |key, expiry|
        key.match?(/\A[0-9a-f]{64}\z/) && expiry.is_a?(Integer) && expiry > now
      end
    rescue Errno::ENOENT, JSON::ParserError
      {}
    end

    def compile_locks
      @hard = AddressRules.new(@failures.select { |_, n| n == HARD }.keys, dns: @dns)
      @soft = AddressRules.new(@failures.select { |_, n| n == MAX_FAILURES }.keys, dns: @dns)
    end

    def save_attempts(attempts)
      Tempfile.create('attempts', File.dirname(@attempts_path)) do |file|
        file.write(JSON.generate(attempts))
        file.close
        File.rename(file.path, @attempts_path)
      end
      @failures = attempts
      compile_locks
    end

    def persist(entries)
      now = timestamp
      entries.delete_if { |_, expiry| expiry <= now }
      Tempfile.create('sessions', File.dirname(@sessions_path)) do |file|
        file.write(JSON.generate(entries))
        file.close
        File.rename(file.path, @sessions_path)
      end
      @remembered = entries
    end

    def derive(password, salt)
      OpenSSL::KDF.pbkdf2_hmac(password, salt: [salt].pack('H*'), iterations: ITERATIONS,
                               length: 32, hash: 'SHA256').unpack1('H*')
    end

    def verify(password)
      data = JSON.parse(@record)
      unless data.is_a?(Hash) && data['algorithm'] == 'PBKDF2-HMAC-SHA256' && data['iterations'] == ITERATIONS &&
             /\A[0-9a-f]{32}\z/.match?(data['salt'].to_s) && /\A[0-9a-f]{64}\z/.match?(data['hash'].to_s)
        raise Problem, 'Invalid admin password file. See the README for recovery.'
      end
      OpenSSL.fixed_length_secure_compare(derive(password, data['salt']), data['hash'])
    rescue JSON::ParserError
      raise Problem, 'Invalid admin password file. See the README for recovery.'
    end
  end
end
