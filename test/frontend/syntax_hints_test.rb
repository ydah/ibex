# frozen_string_literal: true

require_relative "../test_helper"

class SyntaxHintsTest < Minitest::Test
  def test_notation_of_other_generators_gets_the_ibex_form
    {
      "%token A\nrule\ns: A" => "2:1: unexpected character \"%\"; write `token NAME`",
      "%left '+'\nrule\ns: A" => "2:1: unexpected character \"%\"; write `left NAME` between `prechigh` and `preclow`",
      "%{ x %}\nrule\ns: A" =>
        "2:1: unexpected character \"%\"; write the code after `---- header` at the end of the file",
      "rule\ns: '-' A %prec U" => "3:10: unexpected character \"%\"; write `= NAME`",
      "rule\ns -> A" => "3:3: unexpected character \"-\"; write `:` after the name of a rule",
      "// note\nrule\ns: A" =>
        "2:1: expected a declaration or rule, got //; start a comment with `#`",
      "%unknown A\nrule\ns: A" => "2:1: unexpected character \"%\""
    }.each { |body, message| assert_syntax_error message, "class P\n#{body}\nend\n" }
  end

  def test_a_bison_grammar_gets_the_import_command
    assert_syntax_error "1:1: unexpected character \"%\"; run `ibex import bison` to convert a Bison grammar",
                        "%token A\n%%\ns: A;\n"
  end

  def test_a_misspelled_or_misplaced_declaration_gets_a_suggestion
    {
      "tokens A\nrule\ns: A" => "2:1: expected a declaration or rule, got tokens; did you mean `token`?",
      "rules\ns: A" => "2:1: expected a declaration or rule, got rules; did you mean `rule`?",
      "s: A" => "2:1: expected a declaration or rule, got s; write `rule` before the first rule",
      "left A\nrule\ns: A" =>
        "2:1: expected a declaration or rule, got left; write `left NAME` between `prechigh` and `preclow`",
      "prechigh\nleftt A\npreclow\nrule\ns: A" =>
        "3:1: expected left or right or nonassoc or precedence, got leftt; did you mean `left`?",
      "pragma extnded\nrule\ns: A" => "2:8: unknown pragma extnded; did you mean `extended`?",
      "pragma extended\nparser\nalgoritm lalr\nend\nrule\ns: A" =>
        "4:1: unknown parser setting algoritm; did you mean `algorithm`?"
    }.each { |body, message| assert_syntax_error message, "class P\n#{body}\nend\n" }
  end

  def test_an_unclosed_block_or_a_missing_rule_keyword_gets_the_missing_word
    {
      "prechigh\nleft '+'\nrule\ns: A" =>
        "5:2: expected a precedence symbol or preclow, got :; write `preclow` before `rule`",
      "preclow\nleft '+'\nrule\ns: A" =>
        "5:2: expected a precedence symbol or prechigh, got :; write `prechigh` before `rule`",
      "prechigh\nleft 1\npreclow\nrule\ns: A" => "3:6: expected a precedence symbol or preclow, got 1",
      "convert\nA 'x'\nrule\ns: A" =>
        "4:1: expected a quoted Ruby conversion expression; write `end` after the last conversion",
      "token A\ns: A" => "3:2: expected rule, got :; write `rule` before the first rule",
      "start s\ns: A" => "3:2: expected a grammar symbol, got :; write `rule` before the first rule"
    }.each { |body, message| assert_syntax_error message, "class P\n#{body}\nend\n" }
  end

  def test_a_second_end_is_not_reported_as_a_missing_rule
    assert_syntax_error "5:1: expected eof, got end", "class P\nrule\ns: A\nend\nend\n"
    assert_syntax_error "3:1: expected at least one rule, got end", "class P\nrule\nend\n"
  end

  def test_a_class_name_that_ruby_cannot_load_is_an_error
    { "class calc" => "1:7: %s, got calc", "class A::b" => "1:10: %s, got b", "class" => "2:1: %s, got rule" }
      .each do |header, message|
        assert_syntax_error format(message, "expected a class name that starts with an uppercase letter"),
                            "#{header}\nrule\ns: A\nend\n"
      end
  end

  def test_an_unexpected_token_in_a_rule_names_what_can_follow
    assert_syntax_error "3:4: expected a grammar symbol or an action, got :", "class P\nrule\ns: : A\nend\n"
  end

  def test_a_diagnostic_keeps_the_hint_out_of_the_received_text
    result = Ibex::Frontend::Parser.new("class P\nrules\ns: A\nend\n", file: "p.y").parse_with_diagnostics
    diagnostic = result.diagnostics.first

    assert_equal ["a declaration or rule"], diagnostic.expected
    assert_equal "rules", diagnostic.received
    assert_includes diagnostic.message, "did you mean `rule`?"
  end

  private

  def assert_syntax_error(message, source)
    error = assert_raises(Ibex::Error, source) { Ibex::Frontend::Parser.new(source, file: "p.y").parse }
    assert_equal "p.y:#{message}", error.message
  end
end
