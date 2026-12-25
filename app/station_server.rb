# frozen_string_literal: true

# App updates can arrive while the station still has its original Ruby
# installation. Keep the matching Windows server and parser with the app.
if Gem.win_platform?
  unless RUBY_PLATFORM == 'x64-mingw-ucrt' && RbConfig::CONFIG['ruby_version'] == '4.0.0'
    raise LoadError, 'This build of RipStation requires RubyInstaller 4.0 x64 (UCRT).'
  end
  $LOAD_PATH.unshift(File.expand_path('vendor/windows', __dir__))
else
  gem 'puma', '8.2.0'
end
require 'puma'
require 'nio'

module RipStation
  class StationServer < Puma::Server
    # Malformed request diagnostics may contain raw headers and cookies.
    # Do not send those to the station's persisted console log.
    class LogWriter < Puma::LogWriter
      def parse_error(_error, _request)
        stderr.write("Puma rejected a malformed or oversized HTTP request.\n")
      end
    end

    # Puma normally removes Transfer-Encoding after buffering a chunked body.
    # This API only accepts fixed-length JSON. Reject it before buffering.
    class Parser < Puma.default_http_parser
      def execute(env, ...)
        count = super
        raise Puma::HttpParserError, 'Content-Length required' if env.key?('HTTP_TRANSFER_ENCODING')
        count
      end
    end

    attr_reader :port

    def initialize(app, address, port, &blocked)
      @blocked = blocked
      super(app, nil, environment: 'production', log_writer: LogWriter.new($stdout, $stderr), workers: 0,
            min_threads: 1, max_threads: 24, remote_address: :socket,
            first_data_timeout: 10, persistent_timeout: 10, allow_underscore_headers: false,
            http_parser: Parser, http_content_length_limit: BackupFormat::LIMIT)
      # Fail on port conflicts before any drive or queue worker starts.
      @port = add_tcp_listener(address, port).local_address.ip_port
    end

    private

    # Puma calls this in a worker before the first read. Keep DNS lookups
    # off the accept loop. The app also checks each request on reused sockets.
    def process_client(processor, client)
      return super unless blocked_peer?(client)

      close_client_safely(client)
      false
    end

    def blocked_peer?(client)
      @blocked.call(client.peerip)
    rescue IOError, SystemCallError
      true # Peer already disconnected.
    end
  end
end
