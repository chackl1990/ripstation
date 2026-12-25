# frozen_string_literal: true

require 'open3'
require_relative 'store'

module RipStation
  module IsoImages
    class PathError < Problem
      attr_reader :code

      def initialize(code, message)
        @code = code
        super(message)
      end
    end

    module_function

    # Accept a literal Windows path, including Explorer's "Copy as path".
    # Never accept a device namespace, a URL or a path relative to the server.
    def path(raw, folder: false)
      raise Problem, 'Enter a local or UNC path' unless raw.is_a?(String) && raw.size <= 4096
      value = raw.strip.sub(/\A"([^"]+)"\z/, '\1').tr('/', '\\')
      return '' if folder && value.empty?
      begin
        Targets.destination(value)
      rescue Problem
        raise Problem, 'Enter an absolute local path or a UNC share and folder'
      end
      parts = value.start_with?('\\\\') ? value[2..].split('\\').drop(2) : value[3..].split('\\')
      if parts.any? { |part| part.match?(/\A(?:con|prn|aux|nul|conin\$|conout\$|(?:com|lpt)[\d¹²³]) *(?:\.|\z)/i) }
        raise Problem, 'Reserved Windows file name'
      end
      unless folder || (!parts.empty? && parts.last.match?(/\A.+\.iso\z/i) && !value.end_with?('\\'))
        raise Problem, 'Choose an .iso file'
      end
      value
    end

    # Paths travel as data in the child environment. PowerShell receives a
    # fixed script and no command text supplied by a browser.
    def windows(action, **params)
      shell = File.join(ENV.fetch('SystemRoot'), 'System32', 'WindowsPowerShell', 'v1.0', 'powershell.exe')
      script = File.join(__dir__, 'iso_image.ps1')
      env = { 'RIPSTATION_IMAGE' => JSON.generate(params.merge(action: action)) }
      output = Open3.popen2e(env, shell, '-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'RemoteSigned',
                             '-File', script) do |input, stream, child|
        input.close
        reader = Thread.new { stream.binmode.read }
        unless child.join(75)
          Process.kill('KILL', child.pid) rescue nil
          reader.join
          raise Problem, 'Windows did not respond. Check the image and network connection.'
        end
        reader.value.force_encoding('UTF-8').scrub
      end
      result = JSON.parse(output, symbolize_names: true)
      raise Problem, 'Unexpected reply from the Windows ISO helper' unless result.is_a?(Hash)
      raise PathError.new(result[:code], result[:error]) if result[:error]
      result
    rescue JSON::ParserError
      raise Problem, 'Windows could not run the ISO helper. Check PowerShell and the Storage module.'
    end
  end
end
