# frozen_string_literal: true

module StartupScriptsFixture
  def self.check(home)
    folder = File.join(home, 'scripts', 'after_tools_ready')
    FileUtils.mkdir_p(File.join(folder, 'nested'))
    trace = File.join(home, 'order.txt')
    script = <<~'RUBY'
      File.open('order.txt', 'a') { |f| f.puts File.basename(__FILE__) }
    RUBY
    File.write(File.join(folder, 'Z last.rb'), script)
    File.write(File.join(folder, 'alpha.RB'), script + "exit 7\n")
    File.write(File.join(folder, 'broken.rb'), script + <<~'RUBY')
      puts 'ordinary output'
      def inner
        raise 'startup test failure'
      end
      inner
    RUBY
    File.write(File.join(folder, '01 first.rb'), "sleep 0.1\n" + script)
    File.write(File.join(folder, 'ignore.txt'), script)
    File.write(File.join(folder, 'nested', 'ignore.rb'), script)
    journal = RipStation::Journal.new(home, RipStation::Settings.new(home))
    repair = RipStation::ToolRepair.new(home, {}, journal)
    def repair.installed?(_key) = true
    def repair.scan_encoders = nil
    repair.define_singleton_method(:after_tools_ready) { File.write(trace, "ready\n") }
    repair.start
    repair.start
    Timeout.timeout(15) { repair.instance_variable_get(:@after_repair).join }
    expected = ['ready', '01 first.rb', 'alpha.RB', 'broken.rb', 'Z last.rb']
    raise 'Unexpected startup script order' unless File.readlines(trace, chomp: true) == expected
    errors = journal.recent.select { |row| row[:level] == 'error' }.map { |row| row[:message] }
    raise 'Missing script exit status' unless errors.size == 2 && errors.last.include?('alpha.RB · exit 7')
    raise 'Missing diagnostic notice' unless errors.last.include?('No diagnostic output')
    trace = errors.first
    raise 'Missing exception' unless trace.include?('broken.rb · exit 1') && trace.include?('startup test failure')
    raise 'Missing backtrace' unless trace.match?(/broken\.rb:\d+.*inner/) && trace.match?(/from .*broken\.rb:\d+/)
    raise 'Mixed script output' if trace.include?('ordinary output')
    true
  ensure
    repair&.stop
  end
end
