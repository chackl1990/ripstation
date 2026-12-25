# frozen_string_literal: true

require_relative '../install/secret_client'

# Test through the same local setup and session cookie as a new browser.
class AdminClient < Net::HTTP
  def self.setup(web)
    client = new('127.0.0.1', web.port, nil)
    login = client.post('/api/setup', JSON.generate(password: SecureRandom.hex(16)),
                        'Content-Type' => 'application/json', 'X-RipStation' => '1')
    raise login.body unless login.code == '200'
    client.cookie = login['Set-Cookie'].split(';').first
    client
  end

  attr_writer :cookie

  def post(path, body, headers = {}, &block)
    if %w[/api/setup /api/login /api/tmdb /api/smb/connect].include?(path)
      body = SecretClient.seal(self, path, body, headers)
    end
    super(path, body, headers, &block)
  end

  def request(req, ...)
    req['Cookie'] = @cookie if @cookie
    super
  end
end
