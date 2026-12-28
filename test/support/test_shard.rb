# frozen_string_literal: true

require "zlib"

# Runs one of several disjoint parts of the suite when TEST_SHARD is "INDEX/TOTAL".
module TestShard
  def self.install(value)
    match = %r{\A([1-9]\d*)/([1-9]\d*)\z}.match(value)
    raise ArgumentError, "TEST_SHARD must be INDEX/TOTAL: #{value.inspect}" unless match

    index, total = match.captures.map { |part| Integer(part, 10) }
    raise ArgumentError, "TEST_SHARD index exceeds its total: #{value.inspect}" if index > total

    Minitest::Test.singleton_class.prepend(selection(index, total))
  end

  def self.selection(index, total)
    Module.new do
      define_method(:runnable_methods) do
        methods = super()
        # Successive tests of a class go to successive shards, so that a slow class is shared by all of them.
        selected = methods.sort.each_with_index.filter_map do |name, position|
          name if (Zlib.crc32(self.name.to_s) + position) % total == index - 1
        end
        methods & selected
      end
    end
  end
  private_class_method :selection
end
