# frozen_string_literal: true

require 'open3'

module RipStation
  # Only the station's fixed tool paths come here. Never run a monitored
  # application, open a disc or load a codec plug-in to find its version.
  module ToolVersions
    module_function

    def read(key, path)
      case key
      when :dd
        banner(path, '--version')[/\b(\d+\.\d+(?:\.\d+)*)\b/, 1]
      when :ffmpeg, :ffprobe
        banner(path, '-version')[/\A#{key} version ([\w.+-]{1,100})\b/i, 1]
      when :mkvmerge
        banner(path, '--version')[/\Amkvmerge v(\d+(?:\.\d+)+)\b/i, 1]
      when :cue, :avisynth, :mvc, :makemkv
        return unless Gem.win_platform?
        require_relative 'windows'
        value = Windows::FileVersion.read(path)
        value ||= Windows::FileVersion.read(File.join(File.dirname(path), 'makemkv.exe')) if key == :makemkv
        value
      end
    rescue SystemCallError, IOError, LoadError, EncodingError
      nil
    end

    def banner(path, flag)
      Open3.popen2e([path, path], flag) do |stdin, output, child|
        stdin.close
        # Drain the rest of the banner even on systems with a small pipe buffer.
        reader = Thread.new do
          first = output.binmode.gets(4096).to_s
          nil while output.read(8192)
          first
        end
        unless child.join(5)
          Process.kill('KILL', child.pid)
          return ''
        end
        child.value.success? ? reader.value : ''
      end
    end
  end
end
