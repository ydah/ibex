# frozen_string_literal: true

require_relative "../test_helper"

class ConflictSearchTest < Minitest::Test
  def test_configuration_budget_bounds_the_compared_pairs
    source = "class P\nrule\ns: e\ne: t | e e PLUS t\nt: N |\nend\n"
    ast = Ibex::Frontend::Parser.new(source, file: "conflict.y").parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
    state = automaton.states.find { |item| item.conflicts.any? }
    search = Ibex::LALR::ConflictSearch.new(automaton, state, state.conflicts.first, max_configurations: 5000)
    pairs = 0
    search.define_singleton_method(:pair_key) do |left, right|
      pairs += 1
      super(left, right)
    end

    assert_equal :exhausted, search.call.fetch(:status)
    assert_operator pairs, :<, 10_000
  end
end
