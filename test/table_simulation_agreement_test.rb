# frozen_string_literal: true

require_relative "test_helper"
require "ibex/lalr/reduction_loop"

# Compares the steps of a simulation with the events of the generated parser for random grammars.
class TableSimulationAgreementTest < Minitest::Test
  TOKENS = %w[A B C].freeze
  INNER = <<~RUBY
    ---- inner
    def initialize(tokens) = @tokens = tokens.map { |name| [name.to_sym, name] }
    def next_token = @tokens.shift || [false, nil]
  RUBY
  ALGORITHMS = %i[lalr ielr lr1 slr].freeze

  def test_the_steps_are_those_of_the_parser
    results = Hash.new(0)
    each_run do |automaton, parser, tokens|
      result = Ibex::TableSimulation::Simulator.new(automaton).simulate(tokens)
      steps = result.steps.map { |step| [step.action, step.production_id, step.state, step.target_state] }

      assert_equal events(parser, tokens), steps, [automaton.grammar.productions.map(&:to_h), tokens].inspect
      assert_stack(result.steps)
      [result.status, *steps.map(&:first)].each { |name| results[name] += 1 }
    end
    assert_operator results.values.min, :>, 100, results.inspect
  end

  private

  def each_run
    random = Random.new(6)
    60.times do |index|
      automaton = automaton(source(random, extended: index.odd?), ALGORITHMS[index % 4])
      next if Ibex::LALR::ReductionLoop.new(automaton).call

      parser = parser_class(automaton)
      20.times { yield automaton, parser, Array.new(random.rand(0..6)) { TOKENS.sample(random: random) } }
    end
  end

  def assert_stack(steps)
    steps.each_cons(2) { |left, right| assert_equal left.stack_depth_after, right.stack_depth_before }
    steps.each do |step|
      change = { "shift" => 1, "reduce" => 1 - step.rhs_length.to_i }.fetch(step.action, 0)
      assert_equal change, step.stack_depth_after - step.stack_depth_before
    end
  end

  # The events up to the first error, in the form of the steps.
  def events(parser_class, tokens)
    parser = parser_class.new(tokens)
    events = []
    parser.observe { |event| events << event }
    begin
      parser.do_parse
    rescue Ibex::Runtime::ParseError
      nil
    end
    last = events.index { |event| event.type == :error } || events.length
    events[1..last].map { |event| step(event.type.to_s, event.data) }
  end

  def step(type, data)
    return [type, nil, data.fetch("from_state"), data.fetch("state")] if type == "shift"
    return [type, *data.fetch_values("production_id", "pre_state", "goto_state")] if type == "reduce"

    [type, nil, data.fetch("state"), nil]
  end

  def automaton(source, algorithm)
    grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "simulation.y").parse).normalize
    Ibex::LALR::Builder.new(grammar, algorithm: algorithm).build
  end

  def parser_class(automaton)
    namespace = Module.new
    namespace.module_eval(Ibex::Codegen::Ruby.new(automaton).generate, "simulation.rb", 1)
    namespace.const_get(:Simulated)
  end

  def source(random, extended:)
    rules = %w[s x y].map do |name|
      alternatives = Array.new(random.rand(1..3)) do
        Array.new(random.rand(0..3)) { %w[A B C s x y].sample(random: random) }.join(" ")
      end
      "#{name}: #{alternatives.uniq.join(' | ')}\n"
    end
    pragma = "pragma extended\n" if extended
    "class Simulated\n#{pragma}token A B C\nrule\n#{rules.join}end\n#{INNER}"
  end
end
