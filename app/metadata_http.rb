# frozen_string_literal: true

require 'net/http'
require 'timeout'

module RipStation
  # Only Cover Art Archive requests allow redirects. Keep the same size
  # limit on every hop and accept only HTTPS locations on archive hosts.
  module MetadataHTTP
    private

    def download(uri, accept, limit, redirects = 0)
      headers = { 'User-Agent' => "RipStation/#{VERSION} (https://github.com/chackl1990/ripstation)",
                  'Accept' => accept, 'Accept-Encoding' => 'identity' }
      body = ''.b
      location = nil
      Net::HTTP.start(uri.host, 443, use_ssl: true, open_timeout: 4, read_timeout: 6, max_retries: 0) do |http|
        http.request_get(uri.request_uri, headers) do |reply|
          case reply
          when Net::HTTPOK
            reply.read_body do |chunk|
              raise Problem if body.bytesize + chunk.bytesize > limit
              body << chunk
            end
          when Net::HTTPNotFound then return nil
          when Net::HTTPRedirection
            raise Problem unless redirects.positive?
            location = URI.join(uri.to_s, reply.fetch('location'))
            unless location.is_a?(URI::HTTPS) && location.port == 443 && !location.userinfo &&
                   location.host.match?(/\A(?:coverartarchive\.org|(?:[a-z0-9-]+\.)*archive\.org)\z/i)
              raise Problem, 'Unexpected cover redirect'
            end
          else raise Problem, 'Metadata service unavailable'
          end
        end
      end
      location ? download(location, accept, limit, redirects - 1) : body
    end
  end
end
