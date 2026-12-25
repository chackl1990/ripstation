# frozen_string_literal: true

module RipStation
  module ProcessConfig
    NAME = %r{\A[^\\/:*?"<>|\p{Cc}]{1,250}\.exe\z}i
    module_function

    def executable?(path)
      return false unless path.is_a?(String) && path.match?(/\A[A-Za-z]:\\/)
      parts = path[3..].split('\\', -1)
      parts.last&.match?(NAME) && parts.none? do |part|
        part.empty? || part.match?(/[. ]\z|[:<>|*?"\p{Cc}]|\A(?:con|prn|aux|nul|com\d|lpt\d)(?:\.|\z)/i)
      end
    end

    def entry(path, enabled: true)
      { 'path' => path, 'arguments' => '', 'enabled' => enabled, 'on' => true }
    end

    # Legacy names are resolved once. Unresolved names are inert placeholders,
    # never passed to Windows or looked up through PATH.
    def normalize(list, available: [])
      raise Problem, 'Choose up to 32 processes' if list.length > 32
      names = available.group_by { |path| path.split('\\').last.downcase }
      result = {}
      list.each do |value|
        if value.is_a?(String) && value.match?(NAME)
          matches = names.fetch(value.downcase, [])
          item = matches.one? ? entry(matches.first) : entry(value, enabled: false)
          result[item['path'].downcase] ||= item
          next
        end
        unless value.is_a?(Hash) && value.keys.sort == %w[arguments enabled on path] &&
               %w[enabled on].all? { |key| [true, false].include?(value[key]) }
          raise Problem, 'Invalid process settings'
        end
        args = value['arguments']
        unless args.is_a?(String) && args.length <= 2048 && !args.match?(/[\p{Cc}]/)
          raise Problem, 'Enter a single line of start arguments up to 2048 characters'
        end
        path = value['path']
        raise Problem, 'Enter an EXE path' unless path.is_a?(String)
        path = path.strip.tr('/', '\\')
        placeholder = !value['enabled'] && args.empty? && path.match?(NAME)
        unless placeholder || (path.length <= 1024 && executable?(path))
          raise Problem, 'Enter a full local EXE path on the station PC'
        end
        if Gem.win_platform? && !placeholder
          require_relative 'windows_smb'
          raise Problem, 'Choose a local EXE on the station PC' if WindowsSmb.drive_type(WindowsSmb.wide(path[0, 3])) == 4
        end
        key = path.downcase
        raise Problem, 'This EXE path is already listed' if result.key?(key)
        result[key] = value.merge('path' => path)
      end
      result.values
    end
  end
end
