# frozen_string_literal: true

require 'openssl'
require 'base64'
require 'securerandom'
require 'json'

module RipStation
  # Each request gets a short-lived server key. No long-term key file or
  # fallback to plaintext. TLS is still needed to authenticate the server.
  class SecretTransport
    PURPOSES = %w[login setup smb/connect tmdb].freeze
    INVALID = 'Invalid or expired encrypted request. Please try again.'

    def initialize
      @keys = {}
      @lock = Mutex.new
    end

    def issue(purpose, binding)
      raise Problem, 'Unknown encrypted request' unless PURPOSES.include?(purpose)
      id = SecureRandom.hex(32)
      key = OpenSSL::PKey.generate_key('X25519')
      @lock.synchronize do
        deadline = now
        @keys.delete_if { |_, entry| entry.first <= deadline }
        @keys.shift while @keys.length >= 256
        @keys[id] = [deadline + 90, purpose, binding, key]
      end
      { id: id, key: Base64.strict_encode64(OpenSSL::ASN1.decode(key.public_to_der).value.last.value) }
    end

    def open(purpose, binding, envelope)
      raise Problem, INVALID unless envelope.keys.sort == %w[id key nonce sealed] && envelope.values.all?(String)
      id = envelope['id']
      expires, target, owner, key = @lock.synchronize { @keys.delete(id) }
      raise Problem, INVALID unless key && expires > now && target == purpose && owner == binding

      public_key, nonce, sealed = envelope.values_at('key', 'nonce', 'sealed').map { |v| Base64.strict_decode64(v) }
      raise Problem, INVALID unless public_key.bytesize == 32 && nonce.bytesize == 12 && sealed.bytesize > 16
      # SubjectPublicKeyInfo for X25519 (RFC 8410), with a raw 32-byte public key.
      asn = OpenSSL::ASN1
      peer = asn.Sequence([asn.Sequence([asn.ObjectId('1.3.101.110')]), asn.BitString(public_key)])
      shared = key.derive(OpenSSL::PKey.read(peer.to_der))
      info = "RipStation/v1/#{purpose}"
      cipher = OpenSSL::Cipher.new('aes-256-gcm').decrypt
      cipher.key = OpenSSL::KDF.hkdf(shared, salt: id, info: info, length: 32, hash: 'SHA256')
      cipher.iv = nonce
      cipher.auth_tag = sealed.byteslice(-16, 16)
      cipher.auth_data = info
      plaintext = cipher.update(sealed.byteslice(0...-16)) + cipher.final
      data = JSON.parse(plaintext, allow_duplicate_key: false, max_nesting: 4)
      raise Problem, INVALID unless data.is_a?(Hash)
      data
    rescue OpenSSL::OpenSSLError, ArgumentError, JSON::ParserError
      raise Problem, INVALID
    ensure
      shared&.clear
      plaintext&.clear
    end

    private

    def now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end
  end
end
