# frozen_string_literal: true

require_relative "../test_helper"

class NonassociativeCodegenTest < Minitest::Test
  SOURCE = <<~GRAMMAR
    class NonassociativeParser
    prechigh
      nonassoc '<'
      left '+'
    preclow
    rule
    expr: expr '<' expr { result = [:less, val[0], val[2]] }
        | expr '+' expr { result = [:add, val[0], val[2]] }
        | NUM
    end
    ---- inner
    def parse_tokens(tokens) = (@tokens = tokens; do_parse)
    def next_token = @tokens.shift
  GRAMMAR

  def test_every_algorithm_and_table_rejects_a_repeated_operator
    grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(SOURCE, file: "nonassoc.y").parse).normalize
    %i[slr lalr ielr lr1].product(%i[plain compact]) do |algorithm, table|
      automaton = Ibex::LALR::Builder.new(grammar, algorithm: algorithm).build
      [automaton, Ibex::IR::Serialize.load(Ibex::IR::Serialize.dump(automaton))].each do |input|
        namespace = Module.new
        namespace.module_eval(Ibex::Codegen::Ruby.new(input, table: table).generate)
        parser = namespace.const_get(:NonassociativeParser)

        assert_equal [:add, [:less, 1, 2], 3], parser.new.parse_tokens(tokens("<", "+"))
        error = assert_raises(Ibex::Runtime::ParseError) { parser.new.parse_tokens(tokens("<", "<")) }
        assert_equal "'<'", error.token_name
      end
    end
  end

  private

  def tokens(first, second)
    [[:NUM, 1], [first, first], [:NUM, 2], [second, second], [:NUM, 3]]
  end
end
