# frozen_string_literal: true

require_relative "../test_helper"

class RuntimeASTDataTest < Minitest::Test
  # Ruby 3.0 and 3.1 use EmptyNode, and later versions use Data. Both must act the same.
  def test_a_node_without_fields_is_an_immutable_value
    [Ibex::Runtime::ASTData.define, Class.new(Ibex::Runtime::ASTData::EmptyNode)].each do |type|
      node = type.new
      assert_equal [[], [], {}, {}], [type.members, node.members, node.to_h, node.deconstruct_keys(nil)]
      assert_equal node, type.new
      assert_equal 1, [node, type.new].uniq.length
      refute_equal node, Class.new(type).new
      refute_equal node, Object.new
      assert_raises(ArgumentError) { type.new(1) }
    end
    # Data of Ruby 3.2 does not freeze a value without fields.
    empty = Class.new(Ibex::Runtime::ASTData::EmptyNode).new
    assert_predicate empty, :frozen?
    assert_match(/\A#<struct .*>\z/, empty.inspect)
  end
end
