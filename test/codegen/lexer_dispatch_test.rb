# frozen_string_literal: true

require_relative "../test_helper"
require "stringio"

# A long input makes the lexer try only the rules that can start with the next byte.
class LexerDispatchTest < Minitest::Test
  RULES = (%w[
    /if/ /i|\d/ /a?b/ /a*c/ /a{0,1}d/ /\+\+/ /\|/ /(?:e|f)/ /G/i /\n/ /\x68/ /é/ /j+/ /[jk]+/ /(?=l)l/ /\+\+m/ /a/
    /[xy]z/ /-?\d{2}/ /\w(?#c)?~/ /[^a-z\d\s]q/ /[[:upper:]]-/ /[|)]{2}|=/
  ] + ["/ /"]).freeze
  INPUT = "if i b ab aac ad d ++ ++m | e f g G \n h é jjk jj l a 7 yz -42 42 ~ éq G- |) ="

  def test_selects_the_rule_that_a_search_of_every_rule_selects
    patterns = RULES.map { |rule| pattern(rule) }
    input = "#{'a' * 128}#{INPUT}" * 2

    assert_equal expected(patterns, input), tokens(input)
    assert_equal expected(patterns, input), tokens(StringIO.new(input))
    assert_equal (0...RULES.length).to_a, tokens(input).map(&:first).uniq.sort
  end

  def test_reports_text_that_no_rule_matches
    [["!", "no lexer rule matches"], ["\xFF", "input is not valid UTF-8"]].each do |text, message|
      error = assert_raises(Ibex::Runtime::ParseError) { tokens("#{'a' * 128}#{text}") }

      assert_includes error.message, message
      assert_includes error.message, "1:129"
    end
  end

  private

  def pattern(rule)
    body, options = rule.match(%r{\A/(.*)/(i?)\z}).captures
    Regexp.new("\\A(?:#{body})", options == "i" ? Regexp::IGNORECASE : 0)
  end

  def expected(patterns, input)
    found = []
    until input.empty?
      lengths = patterns.map { |pattern| input[pattern]&.length || -1 }
      found << [lengths.index(lengths.max), input[0, lengths.max]]
      input = input[lengths.max..]
    end
    found
  end

  def tokens(input)
    lexer = lexer_class.new.lex(input)
    found = []
    while (token = lexer.next_token).first
      found << token[1]
    end
    found
  end

  def lexer_class
    rules = RULES.each_with_index.map { |rule, index| "on #{rule} { emit :T, [#{index}, lexeme] }" }.join("\n")
    source = "class P\npragma extended\ntoken T\nlexer\n#{rules}\nend\nrule\ns: | s T\nend\n"
    grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "p.y").parse).normalize
    code = Ibex::Codegen::Ruby.new(Ibex::LALR::Builder.new(grammar).build).generate
    Module.new.tap { |container| container.module_eval(code) }.const_get(:P)
  end
end
