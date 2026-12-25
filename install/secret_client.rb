# frozen_string_literal: true

# Used by the installer's loopback smoke test and the HTTP integration tests.
module SecretClient
  def self.seal(http, path, body, headers)
    purpose = path.delete_prefix('/api/')
    response = http.get("/api/secret-key?purpose=#{URI.encode_www_form_component(purpose)}", headers)
    raise 'Key request failed' unless response.code == '200'
    id, key = JSON.parse(response.body).values_at('id', 'key')
    client = OpenSSL::PKey.generate_key('X25519')
    der = OpenSSL::ASN1.decode(client.public_to_der)
    public_key = der.value.last.value
    der.value.last.value = Base64.strict_decode64(key)
    shared = client.derive(OpenSSL::PKey.read(der.to_der))
    info = "RipStation/v1/#{purpose}"
    cipher = OpenSSL::Cipher.new('aes-256-gcm').encrypt
    cipher.key = OpenSSL::KDF.hkdf(shared, salt: id, info: info, length: 32, hash: 'SHA256')
    nonce = cipher.random_iv
    cipher.auth_data = info
    result = cipher.update(body) + cipher.final + cipher.auth_tag
    JSON.generate(id: id, key: Base64.strict_encode64(public_key), nonce: Base64.strict_encode64(nonce),
                  sealed: Base64.strict_encode64(result))
  end
end
