# frozen_string_literal: true

if ENV["IBEX_MUTATION"] == "1"
  require "minitest"
  require "minitest/mock"
  require "mutant/minitest/coverage"
else
  require "minitest/autorun"
  require "minitest/mock"
end

$LOAD_PATH.unshift File.expand_path("../lib", __dir__)
require "ibex"
require "ibex/cli"
require "uri"

# Minitest skips private methods, so a test written below `private` would never run.
module PublicTestMethods
  def method_added(name)
    super
    raise "#{self}##{name} is private and would never run" if
      name.start_with?("test_") && private_method_defined?(name, false)
  end
end
Minitest::Test.extend(PublicTestMethods)

# The programs that tests start are short, and the JVM starts them sooner without its optimizing compiler.
# `--dev` also turns off JRuby's own compiler, and deep recursion then exceeds the stack limit.
ENV["JRUBY_OPTS"] ||= "-J-XX:TieredStopAtLevel=1" if RUBY_ENGINE == "jruby"

# A test process that a test starts must not inherit the shard.
if (shard = ENV.delete("TEST_SHARD"))
  require_relative "support/test_shard"
  TestShard.install(shard)
end

module TestURI
  PARSER = begin
    URI::RFC2396_PARSER
  rescue NameError
    URI::DEFAULT_PARSER
  end
end

module TestRuntimeCapabilities
  class << self
    def allocation_counter?
      before = total_allocated_objects
      return false unless before

      sample = Array.new(128) { Object.new }
      after = total_allocated_objects
      sample.clear
      !after.nil? && after > before
    end

    def make_shareable(value)
      capability = ractor
      return value unless capability.respond_to?(:make_shareable)

      capability.make_shareable(value)
    end

    def ractor_shareable?(value)
      capability = ractor
      capability.shareable?(value) if capability.respond_to?(:shareable?)
    end

    private

    def ractor
      Object.const_get(:Ractor, false) if Object.const_defined?(:Ractor, false)
    end

    def total_allocated_objects
      value = GC.stat[:total_allocated_objects]
      value if value.is_a?(Integer)
    end
  end
end
