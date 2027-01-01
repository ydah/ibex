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
      "rule\ns: A\n ---- inner" => "4:2: unexpected character \"-\"; write `----` at the start of the line",
      "// note\nrule\ns: A" =>
        "2:1: expected a declaration or rule, got //; start a comment with `#`",
      "rule\ns: A\nend\n-- inner" => "5:1: unexpected character \"-\"; write `---- inner`",
      "rule\ns: A\nend\n---footer" => "5:1: unexpected character \"-\"; write `---- footer`",
      "rule\ns ::= A" => "3:3: expected :, got ::; write `:` after the name of a rule",
      "type A Integer\nrule\ns: A" => "2:8: expected a quoted string, got Integer; put it in quotes",
      "token A, B\nrule\ns: A" => "2:8: expected rule, got ,; separate the symbols with spaces",
      "rule\ns: A, B" => "3:5: expected a grammar symbol, got ,; separate the symbols with spaces",
      "%unknown A\nrule\ns: A" => "2:1: unexpected character \"%\""
    }.each { |body, message| assert_syntax_error message, "class P\n#{body}\nend\n" }
  end

  def test_a_bison_grammar_gets_the_import_command
    assert_syntax_error "1:1: unexpected character \"%\"; run `ibex import bison` to convert a Bison grammar",
                        "%token A\n%%\ns: A;\n"
  end

  def test_a_character_that_is_not_ascii_gets_its_code_and_the_similar_ascii_character
    {
      "rule\ns\uFF1A A" => "3:2: unexpected character \"\uFF1A\" (U+FF1A); did you mean \":\"?",
      "rule\ns:\u3000A" => "3:3: unexpected character \"\u3000\" (U+3000); did you mean \" \"?",
      "rule\ns: \u{1F600}" => "3:4: unexpected character \"\u{1F600}\" (U+1F600)"
    }.each { |body, message| assert_syntax_error message, "class P\n#{body}\nend\n" }
    assert_syntax_error "1:1: unexpected character \"\uFEFF\" (U+FEFF)", "\uFEFFclass P\nrule\ns: A\nend\n"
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

  def test_a_misplaced_action_or_a_wrong_token_in_a_group_is_named
    {
      "{ x }\nrule\ns: A" => "2:1: expected a declaration or rule, got  x ",
      "token { x }\nrule\ns: A" => "2:7: expected rule, got  x ",
      "rule\ns { x }: A" => "3:3: expected :, got  x ",
      "pragma extended\nrule\ns: (A { x })" => "4:7: actions inside EBNF groups are not supported",
      "pragma extended\nrule\ns: (A 1) B" => "4:7: expected a grammar symbol or an action, got 1",
      "pragma extended\nrule\ns: (A" => "4:4: unterminated EBNF group"
    }.each { |body, message| assert_syntax_error message, "class P\n#{body}\nend\n" }
  end

  def test_an_unexpected_token_in_a_rule_names_what_can_follow
    assert_syntax_error "3:4: expected a grammar symbol or an action, got :", "class P\nrule\ns: : A\nend\n"
  end

  def test_an_indented_rule_of_the_extended_mode_is_explained
    grammar = ->(rules) { "class P\npragma extended\nrule\n#{rules}\nend\n" }
    { "'x'" => "'x'", "(B)" => "(", "{ 1 }" => " 1 ", "| B" => "|" }.each do |rest, received|
      message = "5:8: expected a grammar symbol or an action, got #{received}; t: on line 5 does not start a rule, " \
                "because it is indented more than the rule before it"
      assert_syntax_error message, grammar.call("s: t\n   t : #{rest}")
    end
    { "s: A\nt: : B" => "5:4", "s: A:t : B" => "4:8", "s: (A\n    B:t : B)" => "5:9" }.each do |rules, place|
      assert_syntax_error "#{place}: expected a grammar symbol or an action, got :", grammar.call(rules)
    end
  end

  def test_a_diagnostic_keeps_the_hint_out_of_the_received_text
    result = Ibex::Frontend::Parser.new("class P\nrules\ns: A\nend\n", file: "p.y").parse_with_diagnostics
    diagnostic = result.diagnostics.first

    assert_equal ["a declaration or rule"], diagnostic.expected
    assert_equal "rules", diagnostic.received
    assert_includes diagnostic.message, "did you mean `rule`?"
  end

  # A declaration does not change the hint for the text after it.
  def test_the_hint_after_each_complete_declaration
    lists = ["token A B", "options no_result_var", "start s t", "%recover sync: A", "%on_error_reduce s"]
    others = ["pragma cst", "expect 1", "expect_rr 1", "error_on_expect_mismatch", "prechigh\n left A\npreclow",
              "preclow\n left A\nprechigh", "convert\n A 'x'\nend", "display A \"a\"", "type A \"X\"",
              "%param a \"X\"", "%printer A { 1 }", "%test accept \"a\"", "include \"a.y\"", "import \"a.y\"",
              "parser\n algorithm lalr\nend", "lexer\n A /a/\nend"]
    (lists + others).each { |declaration| assert_hint "expected rule, got eof", declaration, "" }
    others.each { |declaration| assert_hint "expected a declaration or rule, got )", declaration, ")" }
  end

  private

  def assert_hint(message, declaration, following)
    error = assert_raises(Ibex::Error, declaration) do
      Ibex::Frontend::Parser.new("class P\npragma extended\n#{declaration}\n#{following}", file: "hint.y").parse
    end
    assert_equal message, error.message.sub(/\Ahint.y:\d+:\d+: /, ""), declaration
  end

  def assert_syntax_error(message, source)
    error = assert_raises(Ibex::Error, source) { Ibex::Frontend::Parser.new(source, file: "p.y").parse }
    assert_equal "p.y:#{message}", error.message
  end
end
