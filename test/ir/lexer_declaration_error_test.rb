# frozen_string_literal: true

require_relative "../test_helper"

class LexerDeclarationErrorTest < Minitest::Test
  ERRORS = {
    "" => "4:1: lexer declaration requires at least one rule",
    "state INITIAL do\nA /a/\nend" => "5:1: lexer state INITIAL is reserved",
    "state S do\nA /a/\nend\nstate S do\nA /b/\nend" => "8:1: duplicate lexer state S",
    "A ''" => "5:1: lexer pattern must not be empty",
    'A "\\C-a"' => '5:1: invalid lexer literal: unsupported escape \\C-',
    "A /a*/" => "5:1: lexer pattern must not match an empty string",
    "B /b/" => "5:1: lexer rule references undeclared terminal B; declare it with `token B`",
    "NUMBR /b/" => "5:1: lexer rule references undeclared terminal NUMBR; did you mean NUMBER?",
    "on /a/ { |a, b| emit A }" => "5:1: lexer action accepts exactly one local identifier",
    "on /a/ { |self| emit A }" => '5:1: lexer action parameter "self" is a Ruby keyword'
  }.freeze

  def test_every_invalid_declaration_is_reported_where_it_stands
    ERRORS.each do |rules, message|
      error = assert_raises(Ibex::Error, rules) { normalize(rules) }
      assert_equal "lexer.y:#{message}", error.message, rules
    end
  end

  def test_a_slow_pattern_warning_names_the_token_if_there_is_one
    grammar = normalize("A /(a+)+b/\nskip /(c+)+d/")
    slow = grammar.warnings.select { |warning| warning[:type] == :lexer_redos }
    assert_equal(["A", nil], slow.map { |warning| warning[:symbol] })
    assert_equal([0, 1], grammar.lexer.warnings.map { |warning| warning[:rule] })
  end

  private

  def normalize(rules)
    source = "class P\npragma extended\ntoken A NUMBER\nlexer\n#{rules}\nend\nrule\ns: A\nend\n"
    Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "lexer.y").parse).normalize
  end
end
