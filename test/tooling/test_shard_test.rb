# frozen_string_literal: true

require_relative "../test_helper"
require "open3"
require "rbconfig"
require "tmpdir"

class TestShardTest < Minitest::Test
  NAMES = %w[First Second].product(("a".."e").to_a).map { |suite, name| "#{suite}ShardTest#test_#{name}" }.freeze

  def test_the_shards_run_each_test_exactly_once
    shards = %w[1/3 2/3 3/3].map { |shard| run_suite("TEST_SHARD" => shard) }

    assert shards.none?(&:empty?)
    assert_equal NAMES, shards.flatten.sort
  end

  def test_the_whole_suite_runs_without_a_shard
    assert_equal NAMES, run_suite({}).sort
  end

  def test_an_invalid_shard_stops_the_suite
    ["0/3", "4/3", "1", "a/b"].each do |shard|
      output, status = run_process("TEST_SHARD" => shard)

      refute status.success?, shard
      assert_includes output, "TEST_SHARD"
    end
  end

  private

  def run_suite(environment)
    output, status = run_process(environment)
    assert status.success?, output
    output.scan(/RAN (\S+) nil$/).flatten
  end

  def run_process(environment)
    Dir.mktmpdir("ibex-test-shard") do |directory|
      path = File.join(directory, "shard_test.rb")
      File.write(path, <<~RUBY)
        require "test_helper"
        %w[First Second].each do |suite|
          Object.const_set("\#{suite}ShardTest", Class.new(Minitest::Test) do
            ("a".."e").each do |name|
              define_method("test_\#{name}") do
                $stdout.write("RAN \#{self.class}#test_\#{name} \#{ENV['TEST_SHARD'].inspect}\\n")
              end
            end
          end)
        end
      RUBY
      Open3.capture2e(environment, RbConfig.ruby, "-I#{File.expand_path('..', __dir__)}", path)
    end
  end
end
