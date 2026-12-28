# frozen_string_literal: true

require_relative "../test_helper"

class LexerOptionsTest < Minitest::Test
  GRAMMAR = <<~'GRAMMAR'
    class OptionLexer
    pragma extended
    token WORD PLAIN BLOCK DOT SPACED
    lexer
      WORD /go/i
      PLAIN /no/
      BLOCK /<.>/m
      DOT /\[.\]/
      SPACED /a b/x
      skip / /
    end
    rule
    start: WORD PLAIN BLOCK DOT SPACED { result = val }
    end
  GRAMMAR

  def test_pattern_options_change_only_the_pattern_that_has_them
    ast = Ibex::Frontend::Parser.new(GRAMMAR, file: "options.y").parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
    namespace = Module.new
    namespace.module_eval(Ibex::Codegen::Ruby.new(automaton).generate, "options.rb", 1)
    parser = namespace.const_get(:OptionLexer).new

    assert_equal ["GO", "no", "<\n>", "[.]", "ab"], parser.parse("GO no <\n> [.] ab")
    ["GO NO <\n> [.] ab", "GO no <\n> [\n] ab", "GO no <\n> [.] a b"].each do |input|
      assert_raises(Ibex::Runtime::ParseError, input) { parser.parse(input) }
    end
  end
end
