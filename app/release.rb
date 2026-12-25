# frozen_string_literal: true

require 'net/http'
require 'digest'
require_relative 'store'

module RipStation
  REPO = 'chackl1990/ripstation'

  # Only GitHub metadata determines package names, URLs and expected digests.
  class Release
    TAG = /\Av\d+\.\d+\.\d+(?:-[0-9A-Za-z]+(?:[.-][0-9A-Za-z]+)*)?\z/
    SHA = /\A[0-9a-f]{40}\z/
    DIGEST = /\Asha256:([0-9a-f]{64})\z/
    API = "https://api.github.com/repos/#{REPO}"
    WEB = "https://github.com/#{REPO}"
    SOURCES = %w[release prerelease custom main].freeze
    MAX_ZIP = 128 * 1024 * 1024
    HOSTS = %w[api.github.com github.com codeload.github.com release-assets.githubusercontent.com
               objects.githubusercontent.com].freeze

    attr_reader :installed

    def initialize(home)
      file = File.join(home, 'app', 'update-source.json')
      @installed = "v#{VERSION}"
      return unless File.file?(file)
      metadata = JSON.parse(File.binread(file))
      ref = metadata.fetch('ref')
      @installed = ref if metadata['version'] == VERSION && ref.is_a?(String) && (SHA.match?(ref) || TAG.match?(ref))
    rescue JSON::ParserError, KeyError, TypeError, SystemCallError
      # An installation copied by hand can still use its VERSION file.
    end

    def self.parse(data, installed = "v#{VERSION}")
      tag = data.fetch('tag_name')
      raise Problem, 'Invalid release tag' unless tag.is_a?(String) && TAG.match?(tag) && !data['draft']
      current = TAG.match?(installed) ? installed[1..] : VERSION
      version = Gem::Version.new(tag[1..])
      newer = version > Gem::Version.new(current)
      asset = data.fetch('assets').find { |a| a['name'] == 'RipStation.zip' }
      digest = asset&.fetch('digest', nil).to_s[DIGEST, 1]
      raise Problem, 'No verified RipStation.zip in this release' if newer && !digest
      { tag: tag, ref: tag, newer: newer, older: version < Gem::Version.new(current),
        current: tag == installed, prerelease: !!data['prerelease'], digest: digest,
        published: data['published_at'], url: "#{WEB}/releases/tag/#{tag}" }
    end

    def lookup(source)
      case source
      when 'main' then [main_build]
      when 'release'
        data = get('/releases/latest')
        raise Problem, 'GitHub did not return a stable release' if data['prerelease']
        [self.class.parse(data, installed)]
      when 'prerelease', 'custom'
        rows = published
        if source == 'prerelease'
          row = rows.find { |r| r['prerelease'] }
          raise Problem, 'No public pre-release has been published yet.' unless row
          [self.class.parse(row, installed)]
        else
          rows.filter_map do |row|
            self.class.parse(row, installed)
          rescue Problem
            # Keep unrelated or unpackaged tags out of the installation list.
            nil
          end
        end
      else raise Problem, 'Choose an update source'
      end
    end

    def download(target, file)
      ref = target.fetch(:ref)
      url = if SHA.match?(ref)
              "#{API}/zipball/#{ref}"
            elsif TAG.match?(ref)
              "#{WEB}/releases/download/#{ref}/RipStation.zip"
            else
              raise Problem, 'Invalid update reference'
            end
      File.open(file, 'wb') do |out|
        read(URI(url)) do |chunk|
          raise Problem, 'Update ZIP is too large' if out.pos + chunk.bytesize > MAX_ZIP
          out.write(chunk)
        end
      end
    end

    private

    def published
      rows = []
      page = 1
      loop do
        batch = get("/releases?per_page=100&page=#{page}")
        rows.concat(batch.reject { |row| row['draft'] })
        break if batch.length < 100
        page += 1
      end
      rows.sort_by { |row| row['published_at'].to_s }.reverse
    end

    def main_build
      sha = get('/git/ref/heads/main').dig('object', 'sha')
      raise Problem, 'Invalid main commit' unless SHA.match?(sha)
      # The combined status endpoint omits the identity of the publisher.
      statuses = get("/commits/#{sha}/statuses?per_page=100")
      check = statuses.find { |s| s['context'] == 'ripstation/main-zip' }
      digest = check&.dig('description').to_s[DIGEST, 1]
      run = check&.dig('target_url').to_s[%r{\A#{Regexp.escape(WEB)}/actions/runs/(\d+)\z}, 1]
      waiting = "main #{sha[0, 8]} has no verified ZIP yet. Ruby and Windows tests must pass first."
      unless digest && run && check['state'] == 'success' && check.dig('creator', 'login') == 'github-actions[bot]'
        raise Problem, waiting
      end
      build = get("/actions/runs/#{run}")
      unless build['head_sha'] == sha && build['head_branch'] == 'main' && build['event'] == 'push' &&
             build['path'] == '.github/workflows/test.yml' && build['conclusion'] == 'success'
        raise Problem, waiting
      end
      { tag: "main #{sha[0, 8]}", ref: sha, newer: sha != installed, current: sha == installed,
        digest: digest, url: "#{WEB}/commit/#{sha}", published: build['created_at'] }
    end

    def get(path)
      body = +''.b
      read(URI(API + path)) do |chunk|
        raise Problem, 'GitHub response is too large' if body.bytesize + chunk.bytesize > 16 * 1024 * 1024
        body << chunk
      end
      JSON.parse(body)
    end

    def read(uri, redirects = 4, &block)
      unless uri.is_a?(URI::HTTPS) && HOSTS.include?(uri.host) && uri.port == 443 && !uri.userinfo && redirects >= 0
        raise Problem, 'Unexpected GitHub download location'
      end
      headers = { 'User-Agent' => "RipStation/#{VERSION}", 'Accept' => 'application/vnd.github+json' }
      Net::HTTP.start(uri.host, 443, use_ssl: true, open_timeout: 6, read_timeout: 25, max_retries: 0) do |http|
        http.request_get(uri.request_uri, headers) do |response|
          case response
          when Net::HTTPOK then response.read_body(&block)
          when Net::HTTPRedirection then read(uri.merge(response.fetch('location')), redirects - 1, &block)
          when Net::HTTPNotFound
            raise Problem, 'No public update found. Check repository visibility and published releases.'
          when Net::HTTPForbidden, Net::HTTPTooManyRequests
            raise Problem, 'GitHub limited access. Please try again later.'
          else raise Problem, "GitHub returned HTTP #{response.code}"
          end
        end
      end
    end
  end
end
