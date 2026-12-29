# frozen_string_literal: true

require_relative "../test_helper"

class ConflictSearchTest < Minitest::Test
  def test_configuration_budget_bounds_the_compared_pairs
    source = "class P\nrule\ns: e\ne: t | e e PLUS t\nt: N |\nend\n"
    status, pairs = compared_pairs(source, 5000) { |automaton| automaton.states.find { |state| state.conflicts.any? } }

    assert_equal :exhausted, status
    assert_operator pairs, :<, 10_000
  end

  def test_the_search_stops_at_the_end_of_its_budget_when_an_empty_rule_repeats
    source = "class P\npragma extended\nrule\nl(X): X | { 1 } l(X) COMMA X\nw(X): (X | l(X))?\ns: w(l(N))\nend\n"
    status, pairs = compared_pairs(source, 2000) { |automaton| automaton.states.first }

    assert_equal :exhausted, status
    assert_operator pairs, :<=, 2000
  end

  private

  def compared_pairs(source, budget)
    ast = Ibex::Frontend::Parser.new(source, file: "conflict.y", mode: :extended).parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast, mode: :extended).normalize).build
    state = yield automaton
    search = Ibex::LALR::ConflictSearch.new(automaton, state, state.conflicts.first, max_configurations: budget)
    pairs = 0
    search.define_singleton_method(:each_pair) do |left, right, &block|
      super(left, right) do |*pair|
        pairs += 1
        block.call(*pair)
      end
    end
    [search.call.fetch(:status), pairs]
  end
end
