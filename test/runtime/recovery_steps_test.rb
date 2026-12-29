# frozen_string_literal: true

require_relative "../test_helper"
require "stringio"

# Follows each step of the recovery at `error` rules.
class RecoveryStepsTest < Minitest::Test
  INNER = <<~RUBY
    end
    ---- inner
    attr_reader :errors
    def initialize = (super; @errors = [])
    def on_error(_token, value, _values) = @errors << value
    def next_token = @tokens.shift
    def parse(tokens) = (@tokens = tokens.each_with_index.map { |token, index| [token, index] }; do_parse)
  RUBY
  STATEMENTS = <<~GRAMMAR + INNER
    class StepsParser
    token A B BAD
    rule
    list: list item ';' | item ';'
    item: A | B { yyerror; result = val[0] } | error
  GRAMMAR
  RAISING = <<~GRAMMAR + INNER
    class StepsParser
    token A B C
    rule
    s: error error { yyerror; result = :raised } | s A z { result = val.first(2) }
    z: | B
  GRAMMAR
  # The second BAD comes less than three tokens after the first error, so on_error does not get it.
  TWO_REPORTS = [:A, :A, ";", :BAD, ";", :A, ";", :A, ";", :BAD, ";"].freeze

  def test_the_trace_names_each_step
    output = StringIO.new
    parser = parser_class(STATEMENTS).new
    parser.yydebug = true
    parser.yydebug_output = output
    parser.parse([:A, :BAD, ";"])

    assert_equal <<~TRACE, output.string.gsub("ibex: ", "").gsub(/state \d+/, "state")
      start state
      read A
      shift A -> state
      reduce 2 (1) -> state
      read BAD
      recover: pop state
      recover: shift error -> state
      reduce 4 (1) -> state
      discard BAD during recovery
      recover: pop state
      recover: shift error -> state
      reduce 4 (1) -> state
      read ';'
      shift ';' -> state
      reduce 1 (2) -> state
      read $eof
    TRACE
    states = output.string.scan(/pop state (\d+)|\(1\) -> state (\d+)/).map(&:compact)
    entered, popped = states.each_slice(2).first(2).transpose
    assert_equal entered, popped, "it pops the state that the reduction entered"
  end

  def test_each_recovery_counts_whether_or_not_it_is_reported
    parser = parser_class(STATEMENTS).new
    parser.parse(TWO_REPORTS)
    assert_equal [1, 9], parser.errors

    assert_recoveries(3, TWO_REPORTS)
    assert_recoveries(1, [:A, ";", :BAD, :BAD, ";"])
    assert_recoveries(1, [:B, ";"])
  end

  def test_yyerror_in_an_error_rule_stops_only_its_own_reduction
    parser = parser_class(RAISING).new

    assert_equal [:raised, 3], parser.parse(%i[B C A A])
    assert_equal [0], parser.errors
  end

  private

  def assert_recoveries(count, tokens)
    parser = parser_class(STATEMENTS).new
    parser.resource_limits = Ibex::Runtime::ResourceLimits.new(max_recovery_attempts: count)
    parser.parse(tokens)
    parser.resource_limits = Ibex::Runtime::ResourceLimits.new(max_recovery_attempts: count - 1)
    error = assert_raises(Ibex::Runtime::ResourceLimitError) { parser.parse(tokens) }
    assert_equal [:recovery_attempts, count], [error.resource, error.observed]
  end

  def parser_class(source)
    ast = Ibex::Frontend::Parser.new(source, file: "steps.y").parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
    namespace = Module.new
    namespace.module_eval(Ibex::Codegen::Ruby.new(automaton).generate, "steps.rb", 1)
    namespace.const_get(:StepsParser)
  end
end
