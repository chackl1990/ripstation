# frozen_string_literal: true

require 'open3'
require_relative 'store'

module RipStation
  # The same Windows helper resolves the latest stable x64 build for both
  # installers. Only the server chooses a staging directory and package.
  class RubyInstallerUpdate
    def initialize(home)
      @home = home
    end

    def supported?
      ENV['RIPSTATION_RUBY_UPDATES'] == '1'
    end

    def lookup
      item = JSON.parse(run)
      build = item.fetch('version')
      installed = item.fetch('installed')
      digest = item.fetch('digest')
      valid = [installed, build].all? { |s| s.is_a?(String) && s.match?(/\A\d+\.\d+\.\d+-\d+\z/) }
      raise Problem, 'Invalid RubyInstaller package' unless valid && digest.match?(/\A[a-f0-9]{64}\z/)
      newer = (build.split(/[.-]/).map(&:to_i) <=> installed.split(/[.-]/).map(&:to_i)).positive?
      { tag: "Ruby #{build}", ref: "Ruby #{build}", build: build, installed: installed, current: !newer,
        newer: newer, digest: digest, url: "https://github.com/oneclick/rubyinstaller2/releases/tag/RubyInstaller-#{build}" }
    rescue JSON::ParserError, KeyError, TypeError
      raise Problem, 'Unexpected reply from the RubyInstaller check'
    end

    def stage(target)
      id = SecureRandom.hex(16)
      run('-Id', id, '-Build', target.fetch(:build), '-Digest', target.fetch(:digest))
      id
    rescue StandardError
      discard(id)
      raise
    end

    def discard(id)
      FileUtils.rm_rf(File.join(@home, 'tmp', "ruby-#{id}")) if id&.match?(/\A[0-9a-f]{32}\z/)
    end

    private

    def run(*args)
      shell = File.join(ENV.fetch('SystemRoot'), 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe')
      script = File.join(@home, 'install', 'ruby-update.ps1')
      output, status = Open3.capture2e(shell, '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'RemoteSigned',
                                      '-File', script, *args, chdir: @home, binmode: true)
      output.force_encoding('UTF-8').scrub!
      raise Problem, output.lines.last.to_s.strip unless status.success?
      output
    end
  end
end
