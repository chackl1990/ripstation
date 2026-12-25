# frozen_string_literal: true

require 'tempfile'
require_relative 'store'

module RipStation
  # A failed encoder must never cause another attempt to read an entire disc.
  class EncoderError < Problem; end

  module EncoderProbe
    module_function

    # Encode actual frames. A build listing an encoder says nothing about
    # whether the driver can open it with this resolution and rate control.
    def check!(ffmpeg, cfg, job_log: nil, **format)
      args = BD3D.probe_args(ffmpeg, cfg, **format)
      Tempfile.create('ripstation-encoder') do |log|
        pid = Process.spawn(*args, in: File::NULL, out: File::NULL, err: log)
        child = Process.detach(pid)
        begin
          deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 15
          until child.join(0.1)
            raise Cancelled, 'Cancelled by operator' if block_given? && yield
            raise EncoderError, 'Encoder check timed out' if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline
          end
          job_log&.write("FFmpeg encoder check · exit #{child.value.exitstatus}")
          return if child.value.success?
          log.rewind
          text = log.read(8192).to_s.encode('UTF-8', invalid: :replace, undef: :replace)
          text.each_line { |line| job_log&.write(line, 'FFmpeg') }
          detail = BD3D.error_text(text)
          raise EncoderError, detail.empty? ? "FFmpeg exit #{child.value.exitstatus}" : detail
        ensure
          if child.alive?
            begin
              Process.kill('KILL', pid)
            rescue Errno::ESRCH
              # The encoder exited while the job was being cancelled.
            end
            child.join
          end
        end
      end
    rescue SystemCallError, IOError => e
      raise EncoderError, e.message
    end
  end
end
