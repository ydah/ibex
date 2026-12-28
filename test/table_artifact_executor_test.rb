# frozen_string_literal: true

require_relative "test_helper"
require "ibex/table_artifact"

# Compares the executor with a loop that follows the states of the IR, for every short input.
class TableArtifactExecutorTest < Minitest::Test
  Executor = Ibex::TableArtifact::Executor
  SOURCE = <<~GRAMMAR
    class P
    pragma extended
    start s t
    prechigh
      nonassoc '='
      left '+'
    preclow
    rule
    s: e
     | %empty
    t: '(' t ')'
     | s A
    e: e '+' e
     | e '=' e
     | A
    end
  GRAMMAR

  def test_every_short_input_takes_the_steps_of_the_ir
    automaton = build
    terminals = automaton.grammar.terminals.map(&:id) - [0]
    inputs = (0..3).flat_map { |length| terminals.repeated_permutation(length).to_a }
    %i[plain compact].each do |representation|
      executor = Executor.new(Ibex::TableArtifact.build(automaton, representation: representation))
      automaton.entry_states.each do |entry, state|
        inputs.each do |input|
          expected = follow(automaton, state, input)
          assert_equal expected, facts(executor.recognize(input, entry: entry)), "#{representation} #{entry} #{input}"
          assert_equal expected, facts(executor.recognize([*input, 0], entry: entry.to_sym))
        end
      end
    end
  end

  def test_the_step_limit_is_exact
    automaton = build
    executor = Executor.new(Ibex::TableArtifact.build(automaton))
    input = [token(automaton, "A"), token(automaton, "'+'"), token(automaton, "A")]
    complete = executor.recognize(input)

    assert_equal [:accepted, nil], [complete.status, complete.reason]
    assert_equal facts(complete), facts(executor.recognize(input, max_steps: complete.steps))
    (1...complete.steps).each do |limit|
      result = executor.recognize(input, max_steps: limit)
      assert_equal [:exhausted, limit, "max_steps exceeded"], [result.status, result.steps, result.reason]
      assert_predicate result, :exhausted?
    end
  end

  def test_invalid_requests_are_rejected
    executor = Executor.new(Ibex::TableArtifact.build(build))
    { "max_steps must be positive" => [[], { max_steps: 0 }], "token_ids must be an array" => ["A", {}],
      "$eof may only appear at the end" => [[0, 0], {}],
      "token_ids[1] must be an internal terminal id" => [[2, 9999], {}],
      'unknown parser entry "u"' => [[], { entry: "u" }] }.each do |message, (input, options)|
      assert_equal message, assert_raises(ArgumentError) { executor.recognize(input, **options) }.message
    end
    assert_raises(ArgumentError) { executor.recognize([], max_steps: 1.5) }
    assert_raises(ArgumentError) { executor.recognize([nil]) }
  end

  def test_tables_that_do_not_fit_together_are_rejected
    automaton = build
    production = automaton.grammar.productions.find { |candidate| candidate.rhs.length == 1 }.id
    underflow = damaged(automaton) do |tables|
      tables["actions"]["rows"][0] = []
      tables["default_actions"][0] = -2 - production
    end
    missing = damaged(automaton) { |tables| tables["gotos"]["rows"].map! { [] } }
    input = [token(automaton, "A")]

    assert_equal [:rejected, 1, 0, "reduction underflow"], facts(underflow.recognize(input))
    assert_equal [:rejected, 2, 1, "missing goto after reduction"], facts(missing.recognize(input))
    assert_predicate missing.recognize(input), :rejected?
    refute_predicate Executor.new(Ibex::TableArtifact.build(automaton)).recognize(input), :rejected?
  end

  private

  def damaged(automaton)
    document = JSON.parse(Ibex::TableArtifact.build(automaton, representation: :plain).dump)
    yield document["payload"]["tables"]
    document["identity"]["payload_digest"] = Ibex::TableArtifact::Serializer.digest(document["payload"])
    document["cost"].merge!(
      "canonical_payload_bytes" => Ibex::TableArtifact::Serializer.compact(document["payload"]).bytesize,
      "action_cells" => document["payload"]["tables"]["actions"]["rows"].sum(&:length),
      "goto_cells" => document["payload"]["tables"]["gotos"]["rows"].sum(&:length)
    )
    Executor.new(document)
  end

  def build
    ast = Ibex::Frontend::Parser.new(SOURCE, file: "executor.y", mode: :extended).parse
    Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast, mode: :extended).normalize).build
  end

  def token(automaton, name) = automaton.grammar.symbols.find { |symbol| symbol.name == name }.id
  def facts(result) = [result.status, result.steps, result.consumed_tokens, result.reason]

  def follow(automaton, state, input)
    stack = [state]
    consumed = 0
    (1..).each do |step|
      row = automaton.states.fetch(stack.last)
      action = row.actions[input.fetch(consumed, 0)] || row.default_action
      case action && action[:type]
      when :shift
        stack << action[:state]
        consumed += 1
      when :reduce
        production = automaton.grammar.productions.fetch(action[:production])
        stack.pop(production.rhs.length)
        stack << automaton.states.fetch(stack.last).gotos.fetch(production.lhs)
      when :accept then return [:accepted, step, consumed, nil]
      else return [:rejected, step, consumed, "no parser action"]
      end
    end
  end
end
