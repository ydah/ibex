# frozen_string_literal: true

require_relative "../test_helper"

# Runs one grammar with every kind of action input in each table format and line-mapping mode.
class ActionModesTest < Minitest::Test
  GRAMMAR = <<~'GRAMMAR'
    class ActionModes
    pragma extended
    %param scale "Integer"
    token A B C
    rule
    start: A:left { result = [:middle, left, scale, loc(:left)] } pair:both C {
      note = <<~TEXT
        scale #{scale}
      TEXT
      result = { left: left, middle: val[1], both: both, note: note, span: loc(:both) }
    }
    pair: wrapped
    %inline wrapped: A:first B:second {
      result = { first: first, scale: scale, loc: loc(2) }
      nil
    } | B
    end
    ---- inner
    def parse_tokens(tokens) = (@tokens = tokens; do_parse)
    def next_token = @tokens.shift
  GRAMMAR
  MODES = %i[compact plain].product([true, false]).freeze

  def test_actions_receive_the_same_inputs_in_every_mode
    MODES.each do |table, line_convert|
      result = parse(GRAMMAR, table, line_convert, %i[A A B C])

      assert_equal [:middle, 1, 7, location(1)], result.fetch(:middle), [table, line_convert]
      assert_equal({ first: 2, scale: 7, loc: location(3) }, result.fetch(:both), [table, line_convert])
      assert_equal [1, "scale 7\n"], result.values_at(:left, :note)
      assert_equal [location(2), location(3)], [result.fetch(:span).start, result.fetch(:span).finish]
    end
  end

  def test_the_result_of_an_action_without_an_assignment_is_the_first_value
    source = GRAMMAR.sub("| B\n", "| B { :ignored }\n").sub(/start: .*?^}\n/m, "start: pair C { :ignored }\n")

    MODES.each { |table, line_convert| assert_equal 1, parse(source, table, line_convert, %i[B C]) }
  end

  private

  def parse(source, table, line_convert, tokens)
    ast = Ibex::Frontend::Parser.new(source, file: "modes.y", mode: :extended).parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast, mode: :extended).normalize).build
    generated = Ibex::Codegen::Ruby.new(automaton, table: table, line_convert: line_convert).generate
    namespace = Module.new
    namespace.module_eval(generated, "modes.rb", 1)
    namespace.const_get(:ActionModes).new(scale: 7).parse_tokens(
      tokens.each_with_index.map { |token, index| [token, index + 1, location(index + 1)] }
    )
  end

  def location(column)
    { file: "input", line: 1, column: column }
  end
end
