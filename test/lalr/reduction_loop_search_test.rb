# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/lalr/reduction_loop"

# Compares the finder with a plain parser loop that tries every short input of small random grammars.
class ReductionLoopSearchTest < Minitest::Test
  ALGORITHMS = %i[slr lalr ielr lr1].freeze
  LIMIT = 200

  def test_a_rule_can_repeat_without_deriving_itself
    grammar = normalize("class P\nrule\ns: s b Y |\nb: s\nend\n")
    found = find(Ibex::LALR::Builder.new(grammar, algorithm: :ielr).build)

    assert_equal ["s", ["Y"]], [grammar.symbol_by_id(found[:production].lhs).name, found[:tokens]]
  end

  def test_no_input_that_never_stops_is_missed
    random = Random.new(3)
    looping = 0
    1_200.times do |index|
      source = random_source(random)
      automaton = Ibex::LALR::Builder.new(normalize(source), algorithm: ALGORITHMS[index % 4]).build
      endless = inputs(automaton).any? { |input| endless?(automaton, input) }
      found = find(automaton)
      looping += 1 if endless
      assert found, "#{automaton.algorithm}\n#{source}" if endless
      assert_nil found, "#{automaton.algorithm}\n#{source}" if automaton.states.all? { |state| state.conflicts.empty? }
    rescue Ibex::Error
      next
    end

    assert_operator looping, :>, 50
  end

  private

  def find(automaton) = Ibex::LALR::ReductionLoop.new(automaton).call

  def normalize(source)
    Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "loop.y").parse).normalize
  end

  def random_source(random)
    rules = %w[s a b].map do |name|
      alternatives = Array.new(random.rand(1..3)) do
        Array.new(random.rand(0..3)) { %w[s a b s a b X Y].sample(random: random) }.join(" ")
      end
      "#{name}: #{alternatives.uniq.join(' | ')}\n"
    end
    "class P\nrule\n#{rules.join}end\n"
  end

  def inputs(automaton)
    terminals = automaton.grammar.terminals.reject(&:reserved).map(&:id)
    (0..3).flat_map { |length| terminals.repeated_permutation(length).to_a }
  end

  def endless?(automaton, input)
    stack = [automaton.entry_states.values.first]
    reductions = 0
    while reductions < LIMIT
      row = automaton.states.fetch(stack.last)
      action = row.actions[input.first || 0] || row.default_action
      case action && action[:type]
      when :shift
        stack << action[:state]
        input = input.drop(1)
        reductions = 0
      when :reduce
        production = automaton.grammar.productions.fetch(action[:production])
        stack.pop(production.rhs.length)
        stack << automaton.states.fetch(stack.last).gotos.fetch(production.lhs)
        reductions += 1
      else return false
      end
    end
    true
  end
end
