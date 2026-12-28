# frozen_string_literal: true

require_relative "../test_helper"

class AnalysisDigraphTest < Minitest::Test
  def test_every_small_graph
    vertices = [0, 1, 2]
    successors = (0..3).flat_map { |size| vertices.combination(size).to_a }
    successors.repeated_permutation(3) { |edges| assert_closure([1, 2, 4], edges) }
  end

  def test_random_graphs
    random = Random.new(5)
    200.times do
      size = random.rand(1..14)
      edges = Array.new(size) { Array.new(random.rand(0..3)) { random.rand(size) } }
      assert_closure(Array.new(size) { |vertex| random.rand < 0.7 ? 1 << vertex : 0 }, edges)
    end
  end

  def test_a_deep_graph_needs_no_deep_stack
    size = 50_000
    chain = Array.new(size) { |vertex| vertex + 1 < size ? [vertex + 1] : [] }
    values = Array.new(size, 0)
    values[-1] = 1

    assert_equal [1], Ibex::Analysis::Digraph.closure(values, chain).uniq
    assert_equal [1], Ibex::Analysis::Digraph.closure(values, chain[0..-2] << [0]).uniq
  end

  def test_each_value_needs_its_edges
    assert_equal [], Ibex::Analysis::Digraph.closure([], [])
    assert_raises(ArgumentError) { Ibex::Analysis::Digraph.closure([1], []) }
  end

  private

  def assert_closure(values, edges)
    expected = values.each_index.map do |vertex|
      reached = [vertex]
      reached.each { |from| reached.concat(edges.fetch(from) - reached) }
      reached.reduce(0) { |bits, to| bits | values.fetch(to) }
    end
    before = values.dup
    assert_equal expected, Ibex::Analysis::Digraph.closure(values, edges), edges.inspect
    assert_equal before, values
  end
end
