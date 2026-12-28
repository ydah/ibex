# frozen_string_literal: true

require "open3"

# Runs the default Rake task as parallel processes. CHECKS lists test shards such as `1/4`, and `lint`.
parts = ENV.fetch("CHECKS", "1/4 2/4 3/4 4/4 lint").split

# RuboCop uses one thread on JRuby, so the files are shared between processes there.
def lint_commands
  return [[{}, "bundle", "exec", "rake", "lint"]] unless RUBY_ENGINE == "jruby"

  files, status = Open3.capture2("bundle", "exec", "rubocop", "--list-target-files")
  abort "RuboCop cannot list its files" unless status.success?
  paths = files.lines(chomp: true)
  paths.each_slice((paths.length / 4.0).ceil).map do |slice|
    [{ "JRUBY_OPTS" => "--dev" }, "bundle", "exec", "rubocop", *slice]
  end
end

commands = parts.flat_map do |part|
  runs = part == "lint" ? lint_commands : [[{ "TEST_SHARD" => part }, "bundle", "exec", "rake", "test"]]
  runs.map { |command| [part, command] }
end

failed = commands.map do |part, command|
  Thread.new do
    status = Open3.popen2e(*command) do |input, output, waiter|
      input.close
      output.each_line { |line| $stdout.write("[#{part}] #{line}") }
      waiter.value
    end
    part unless status.success?
  end
end.filter_map(&:value).uniq
abort "failed: #{failed.join(', ')}" unless failed.empty?
