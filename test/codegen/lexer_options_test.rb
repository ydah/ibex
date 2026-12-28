# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/frontend/regenerator"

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

  ENDINGS = <<~'GRAMMAR'
    class EndingLexer
    pragma extended
    token WORD CAFE GAP
    display WORD "語\s1"
    lexer
      WORD /go # a comment (/x
      CAFE "café"
      GAP "\s\0"
    end
    rule
    start: WORD CAFE GAP { result = val }
    end
  GRAMMAR

  def test_a_trailing_comment_and_quoted_literals_mean_what_ruby_means
    ast = Ibex::Frontend::Parser.new(ENDINGS, file: "endings.y").parse
    assert_equal ast.to_h, Ibex::Frontend::BootstrapParser.new(ENDINGS, file: "endings.y").parse.to_h
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
    assert_equal "語 1", automaton.grammar.symbol("WORD").display_name
    Ibex::IR::Validator.validate(Ibex::IR::Serialize.dump(automaton))
    namespace = Module.new
    namespace.module_eval(Ibex::Codegen::Ruby.new(automaton).generate, "endings.rb", 1)
    assert_equal ["go", "café", " \0"], namespace.const_get(:EndingLexer).new.parse("gocafé \0")
  end

  def test_a_pattern_cannot_close_the_group_around_it
    ast = Ibex::Frontend::Parser.new(ENDINGS.sub("go # a comment (/x", "go)|(no/"), file: "endings.y").parse
    error = assert_raises(Ibex::Error) { Ibex::Normalizer.new(ast).normalize }
    assert_match(/\Aendings.y:6:3: invalid lexer regular expression: unmatched close parenthesis/, error.message)
  end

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
