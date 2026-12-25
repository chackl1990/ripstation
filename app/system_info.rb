# frozen_string_literal: true

require 'rbconfig'
require 'json'
require_relative 'station_server'

module RipStation
  # Read the station's runtime once. A browser may be on another operating
  # system and a RipStation update does not replace the installed Ruby.
  module SystemInfo
    module_function

    def read(installed, started)
      { product: PRODUCT_NAME, version: VERSION, stage: RELEASE_STAGE, installed: installed, started: started,
        ruby: RUBY_VERSION, platform: RUBY_PLATFORM, executable: RbConfig.ruby, puma: Puma::Const::PUMA_VERSION,
        installer_ruby: installer_ruby, windows: windows_version }
    end

    def installer_ruby
      manifest = JSON.parse(File.binread(File.expand_path('../install/packages.json', __dir__)))
      manifest.dig('ruby', 'url').to_s[%r{/rubyinstaller-(\d+\.\d+\.\d+)-\d+-}i, 1]
    rescue SystemCallError, JSON::ParserError, TypeError
      nil
    end

    def windows_version
      return unless Gem.win_platform?
      require 'win32/registry'
      Win32::Registry::HKEY_LOCAL_MACHINE.open('SOFTWARE\Microsoft\Windows NT\CurrentVersion') do |key|
        values = %w[ProductName CurrentBuildNumber UBR DisplayVersion ReleaseId].to_h do |name|
          [name, key[name]]
        rescue Win32::Registry::Error
          [name, nil]
        end
        windows_details(values)
      end
    rescue LoadError, StandardError
      nil
    end

    def windows_details(values)
      product = values['ProductName'].to_s
      build = values['CurrentBuildNumber']
      # Some Windows 11 installations still report Windows 10 in ProductName.
      product = product.sub(/\AWindows 10\b/, 'Windows 11') if build.to_i >= 22_000
      { name: product.empty? ? 'Windows' : product, release: values['DisplayVersion'] || values['ReleaseId'],
        build: [build, values['UBR']].compact.join('.') }
    end
  end
end
