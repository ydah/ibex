# frozen_string_literal: true

require_relative "test_helper"

# Runs every short token sequence of small random grammars and compares the errors with the found sentences.
class ErrorSentenceSearchTest < Minitest::Test
  LENGTH = 4
  TOKENS = %w[A B].freeze
  SEQUENCES = (0...LENGTH).flat_map { |length| TOKENS.repeated_permutation(length).to_a }
                          .product([*TOKENS, "$eof"]).map { |tokens, last| [*tokens, last] }.freeze

  def test_the_sentences_are_the_shortest_ones
    unreached = automata(60).count do |automaton|
      expected = SEQUENCES.group_by { |tokens| error_state(automaton, tokens) }
                          .transform_values { |sequences| sequences.map(&:length).min }
      expected.delete(nil)
      found = Ibex::ErrorMessages::SentenceSearch.new(automaton, max_tokens: LENGTH).all

      lengths = found.transform_values { |witness| witness.tokens.length }
      assert_equal expected.sort, lengths.to_a
      found.each { |state, witness| assert_equal state, error_state(automaton, witness.tokens) }
      targets = Ibex::ErrorMessages::SentenceSearch.new(automaton).targets
      assert_empty expected.keys - targets
      (targets - expected.keys).any?
    end
    assert_operator unreached, :<, 30
  end

  def test_a_search_that_spends_its_budget_still_finds_real_sentences
    counts = automata(30).map do |automaton|
      search = Ibex::ErrorMessages::SentenceSearch.new(automaton, max_tokens: LENGTH, max_configurations: 2)
      search.all.each do |state, witness|
        assert_equal [state, state], [witness.state, error_state(automaton, witness.tokens)]
      end.length
    end
    assert_operator counts.sum, :>, 30
  end

  def test_the_state_of_each_sequence
    automata(20).each do |automaton|
      search = Ibex::ErrorMessages::SentenceSearch.new(automaton)
      SEQUENCES.each do |tokens|
        state = error_state(automaton, tokens)
        # An error before the last token belongs to a shorter sequence.
        state = nil if tokens.length > 1 && error_state(automaton, tokens[0...-1])
        assert_equal [state], [search.state_for(tokens)], tokens.inspect
      end
      assert_nil search.state_for([])
      assert_nil search.state_for(["A"], entry: "missing")
      assert_nil search.state_for(["UNKNOWN"])
    end
  end

  def test_the_limits
    automaton = automata(1).first
    { { max_tokens: 0 } => /max_tokens/, { max_configurations: 0 } => /max_configurations/ }.each do |limit, message|
      error = assert_raises(ArgumentError) { Ibex::ErrorMessages::SentenceSearch.new(automaton, **limit) }
      assert_match message, error.message
    end
  end

  private

  # The state that rejects a token, as the generated parser finds it, or nil.
  def error_state(automaton, tokens)
    stack = [automaton.entry_states.fetch("s")]
    tokens.each do |name|
      while (action = only_reduction(automaton, stack.last))
        reduce(automaton, stack, action)
      end
      while (action = action_for(automaton, stack.last, name)) && action.fetch(:type) == :reduce
        reduce(automaton, stack, action)
      end
      return stack.last if action.nil? || action.fetch(:type) == :error

      stack.push(action.fetch(:state)) if action.fetch(:type) == :shift
    end
    nil
  end

  def action_for(automaton, state_id, name)
    state = automaton.states.fetch(state_id)
    state.actions.fetch(automaton.grammar.symbol(name).id, state.default_action)
  end

  # A parser of a compatible grammar runs the only possible reduction before it reads a token.
  def only_reduction(automaton, state_id)
    return if automaton.grammar.mode == :extended

    state = automaton.states.fetch(state_id)
    actions = [state.default_action, *state.actions.values].compact.uniq
    actions.first if actions.length == 1 && actions.first.fetch(:type) == :reduce
  end

  def reduce(automaton, stack, action)
    production = automaton.grammar.productions.fetch(action.fetch(:production))
    stack.pop(production.rhs.length)
    stack.push(automaton.states.fetch(stack.last).gotos.fetch(production.lhs))
  end

  def automata(count)
    random = Random.new(9)
    pragmas = ["", "pragma extended\n"].cycle
    grammars = Enumerator.produce do
      rules = %w[s t u].map { |name| "#{name}: #{alternatives(random).map { |items| items.join(' ') }.join(' | ')}\n" }
      ast = Ibex::Frontend::Parser.new("class P\n#{pragmas.next}token A B\nrule\n#{rules.join}end\n", file: "g.y").parse
      Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
    end
    # Without conflicts, no cycle of empty reductions can keep the parser from reading a token.
    grammars.lazy.select { |automaton| automaton.conflict_summary.values_at(:sr, :rr) == [0, 0] }.first(count)
  end

  def alternatives(random)
    Array.new(random.rand(1..3)) { Array.new(random.rand(0..3)) { %w[A B A B t u s].sample(random: random) } }.uniq
  end
end
