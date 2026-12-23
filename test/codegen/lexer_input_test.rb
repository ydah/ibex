# frozen_string_literal: true

require_relative "../test_helper"

class GeneratedLexerInputTest < Minitest::Test
  GRAMMAR = <<~'IBEX'
    class InputLexer
    pragma extended
    token WORD NUM QUOTED
    lexer
      skip /\s+/
      WORD /\p{L}+/
      NUM /\d+/
      QUOTED /"[^"]*"/
    end
    rule
    start: item*
    item: WORD | NUM | QUOTED
    end
  IBEX

  def test_work_per_token_does_not_grow_with_the_input
    skip "allocation counts are unavailable" unless TestRuntimeCapabilities.allocation_counter?

    parser_class = build(GRAMMAR)
    small, large = [200, 2_000].map do |lines|
      parser = parser_class.new.lex("12 word\n" * lines)
      before = GC.stat[:total_allocated_objects]
      nil while parser.next_token.first
      (GC.stat[:total_allocated_objects] - before).fdiv(lines)
    end

    assert_in_delta small, large, small * 0.2
  end

  private

  def build(source)
    ast = Ibex::Frontend::Parser.new(source, file: "input.y", mode: :extended).parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast, mode: :extended).normalize).build
    container = Module.new
    container.module_eval(Ibex::Codegen::Ruby.new(automaton).generate, "input_lexer.rb")
    container.const_get(:InputLexer)
  end
end
