# frozen_string_literal: true

# Preloaded only in the isolated startup script process. The parent owns
# the journal and supplies the script name. Keep puts and warn native.
$stdout.sync = true
module RipStationScriptLog
  private

  %w[error info debug].each do |level|
    define_method(level) do |*messages|
      messages.each do |message|
        message.to_s.each_line { |line| $stdout.puts("\x1eRipStation:#{level} #{line}") }
      end
      nil
    end
  end
end

extend RipStationScriptLog
