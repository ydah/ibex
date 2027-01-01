# frozen_string_literal: true

require_relative "../test_helper"

class ParserModeChecksTest < Minitest::Test
  DECLARATIONS = {
    "%expect-rr 1" => "2:1: expect-rr declarations",
    "%param ctx" => "2:1: %param",
    "%printer NUM { 1 }" => "2:1: %printer",
    "start s t" => "2:1: multiple start symbols",
    "%recover sync: NUM" => "2:1: %recover",
    "%on_error_reduce s" => "2:1: %on_error_reduce",
    "%test accept \"NUM\"" => "2:1: %test",
    "lexer\n  NUM /1/\nend" => "2:1: lexer declarations",
    "parser\n  algorithm ielr\nend" => "2:1: parser declarations",
    "prechigh\n  precedence NUM\npreclow" => "3:3: %precedence",
    "display NUM \"number\"" => "2:1: display declarations"
  }.freeze
  RULES = {
    "s: A @node N(a)" => "3:6: @node",
    "s: %empty" => "3:4: %empty",
    "s: A:x" => "3:5: named references",
    "s: (A | B)" => "3:4: EBNF groups",
    "s: A?" => "3:5: EBNF suffixes",
    "s: separated_list(A, B)" => "3:4: separated lists",
    "s: separated_nonempty_list(A, B)" => "3:4: separated lists",
    "s: pair(A)\npair(X): X" => "3:8: parameterized rules",
    "%inline s: A" => "3:1: inline rules"
  }.freeze
  # These are wrong in both modes, or in the extended mode only.
  ERRORS = {
    "%param\nctx \"Integer\"" => "2:1: %param declaration must be written on one line",
    "%param ctx\n\"Integer\"" => "2:1: %param declaration must be written on one line",
    "display NUM\n\"number\"" => "2:1: display declaration must be written on one line",
    "%recover skip: NUM" => "2:10: expected sync, got skip",
    "%test maybe \"NUM\"" => "2:7: expected accept or reject, got maybe",
    "%test accept 'NUM'" => "2:14: %test source must use a double-quoted string",
    "%test accept \"\\xZ\"" => "2:14: invalid %test source: unsupported escape \\xZ",
    "convert\nNUM\nend" => "3:1: expected a quoted Ruby conversion expression",
    "convert\nNUM '1' ID end" => "3:9: expected a quoted Ruby conversion expression",
    "convert\nNUM '1' '2'\nend" => "3:9: expected a quoted Ruby conversion expression",
    "prechigh\nleft\npreclow" => "3:1: expected at least one precedence symbol",
    "expect NUM" => "2:8: expected integer, got NUM",
    "type NUM Integer" => "2:10: expected a quoted string, got Integer; put it in quotes"
  }.freeze

  def test_each_extension_needs_the_extended_mode
    sources = DECLARATIONS.transform_keys { |text| declaration(text) }
                          .merge(RULES.transform_keys { |text| "class P\nrule\n#{text}\nend\n" })
    sources.each do |source, message|
      assert_equal "g.y:#{message} require extended mode", error(source, :default)
      parse(source, :extended)
      parse(source.sub("class P\n", "class P pragma extended\n"), :default)
    end
  end

  def test_a_wrong_declaration_is_reported_at_its_place
    ERRORS.each { |text, message| assert_equal "g.y:#{message}", error(declaration(text), :extended) }
  end

  def test_a_string_after_a_token_is_an_alias_only_in_the_extended_mode
    source = declaration("token NUM \"number\"")
    tokens = %i[default extended].map { |mode| parse(source, mode).declarations.fetch(0) }

    assert_equal [["NUM", "\"number\""], ["NUM"]], tokens.map(&:names)
    assert_equal [nil, { "NUM" => "number" }], tokens.map(&:aliases)
  end

  def test_line_breaks_do_not_separate_conversions
    expected = [%w[NUM 1], ["'+'", ":plus"]]
    ["convert\nNUM '1'\n'+' ':plus'\nend", "convert NUM '1' '+' ':plus' end",
     "convert\nNUM\n'1' '+'\n':plus'\nend"].each do |text|
      pairs = parse(declaration(text), :default).declarations.fetch(0).pairs
      assert_equal(expected, pairs.map { |pair| [pair.name, pair.expression] })
    end
  end

  def test_an_unknown_mode_is_rejected
    error = assert_raises(ArgumentError) { Ibex::Frontend::GeneratedParser.new([], mode: :strict) }
    assert_equal "mode must be :default or :extended", error.message
  end

  private

  def declaration(text) = "class P\n#{text}\nrule\ns: NUM\nt: NUM\nend\n"

  def parse(source, mode) = Ibex::Frontend::Parser.new(source, file: "g.y", mode: mode).parse

  def error(source, mode)
    assert_raises(Ibex::Error, source) { parse(source, mode) }.message.lines.first.chomp
  end
end
