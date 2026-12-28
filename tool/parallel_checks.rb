# frozen_string_literal: true

require "open3"

# Runs the default Rake task as parallel processes. CHECKS lists test shards such as `1/4`, and `lint`.
parts = ENV.fetch("CHECKS", "1/4 2/4 3/4 4/4 lint").split

failed = parts.map do |part|
  environment, task = part == "lint" ? [{}, part] : [{ "TEST_SHARD" => part }, "test"]
  Thread.new do
    status = Open3.popen2e(environment, "bundle", "exec", "rake", task) do |input, output, waiter|
      input.close
      output.each_line { |line| $stdout.write("[#{part}] #{line}") }
      waiter.value
    end
    part unless status.success?
  end
end.filter_map(&:value)
abort "failed: #{failed.join(', ')}" unless failed.empty?
