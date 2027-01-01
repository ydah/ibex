# frozen_string_literal: true

require_relative "../test_helper"

class LexerChecksTest < Minitest::Test
  def test_reports_an_emitted_name_that_is_similar_to_a_terminal
    {
      "emit :NUMBR" => ["NUMBR; did you mean NUMBER?"], "|s| emit(:NUMBR, s)" => ["NUMBR; did you mean NUMBER?"],
      "emit :NUMBER # emit :NUMBR" => [], "log.emit :NUMBR; skip" => [], "p 'emit :NUMBR'; skip" => [],
      "emit :INVALID" => [], "emit NUMBR" => []
    }.each do |action, expected|
      source = grammar("on /a/ { #{action}\n }")

      assert_equal expected, symbols(source, :undeclared_emission), action
      assert_empty warnings(source.sub("lexer", "convert\n NUMBER ':NUMBR'\nend\nlexer")), action
    end
  end

  def test_reports_a_state_that_the_lexer_does_not_have
    {
      "push_state :STRNG; skip" => ["STRNG; did you mean STRING?"], "push_state(:OTHER); skip" => ["OTHER"],
      "self.lexer_state = :STRNG; skip" => ["STRNG; did you mean STRING?"],
      "push_state :STRING; self.lexer_state = :INITIAL; skip" => [], "push_state name; skip" => []
    }.each do |action, expected|
      state = "state STRING do\nNUMBER /b/ { pop_state }\nend"

      assert_equal expected, symbols(grammar("on /a/ { #{action} }\n#{state}"), :unknown_lexer_state), action
      assert_equal expected, symbols(grammar("NUMBER /a/\n#{state}", "{ #{action} }"), :unknown_lexer_state), action
    end
  end

  def test_reports_a_rule_that_an_earlier_rule_always_replaces
    {
      "ID /[a-z]+/\nIF 'if'" => ["ID (line 5)"], "ID /[a-z]+/\nIF /if\\b/" => ["ID (line 5)"],
      "skip /\\s+/\nIF \"\\n\"" => ["/\\s+/ (line 5)"], "ID /\"[^\"]*\"/\nIF '\"\"'" => ["ID (line 5)"],
      "IF 'if'\nID /[a-z]+/" => [], "ID /[a-z]/\nIF 'if'" => [], "ID /[a-z]+/\nIF 'IF'" => [],
      "ID /[a-z]+/\nIF /if/i" => [], "ID /[a-z]+/\nIF /if[0-9]?/" => [], "ID /[a-z]+(?!x)/\nIF 'if'" => [],
      "ID /[a-z]+/\nstate S do\nIF 'if'\nend" => []
    }.each { |rules, expected| assert_equal expected, symbols(grammar(rules), :unselected_lexer_rule), rules }
  end

  def test_reports_a_terminal_that_the_lexer_never_emits
    rules = "NUMBER /1/\nID /[a-z]/"
    {
      rules => ["IF"], "#{rules}\nIF '('" => [], "#{rules}\non /2/ { emit :IF }" => [],
      "#{rules}\non /2/ { emit name }" => [], "#{rules}\non /2/ { emit \"\#{name}\" }" => [],
      "#{rules}\non /2/ { emit('+') }" => ["IF"]
    }.each { |lexer, expected| assert_equal expected, terminals(grammar(lexer)), lexer }

    assert_empty terminals("#{grammar(rules)}---- inner\ndef keyword = emit(:IF)\n")
    assert_equal ["IF", "'+'"], terminals(grammar(rules).sub("ID IF ", "ID IF '+' error"))
    assert_empty terminals("class P\nrule\ns: NUMBER\nend\n")
    assert_empty terminals(grammar(rules).sub("lexer", "convert\n NUMBER '1'\nend\nlexer"))
  end

  def test_reports_an_on_rule_that_cannot_emit_or_skip
    {
      "push_state :INITIAL" => 1, "|t| @text << t; nil" => 1, "@text = +'' # skip" => 1,
      "|t| size = t.size; @n += size" => 1,
      "self.lexer_state = :INITIAL" => 1, "p = 1; puts.skip; :skip" => 0, "@list.skip(:emit)" => 1, "" => 1,
      "skip" => 0, "emit :ID" => 0, "|t| t == 'a' ? emit(:ID) : nil" => 0, "finish" => 0, "self.finish" => 0,
      "raise 'x'" => 0, "@text = \"\#{skip}\"" => 0, "yield_self(&:x)" => 0
    }.each { |action, count| assert_equal count, silent(grammar("on /a/ { #{action}\n }")), action }

    assert_equal 0, silent(grammar("NUMBER /a/ { |t| @n = t }\nskip /b/ { |t| @n = t }"))
  end

  private

  def silent(source) = warnings(source).count { |warning| warning[:type] == :silent_lexer_rule }

  def terminals(source)
    warnings(source).filter_map { |warning| warning[:symbol] if warning[:type] == :unemitted_terminal }
  end

  def grammar(rules, action = "")
    "class P\npragma extended\ntoken NUMBER ID IF\nlexer\n#{rules}\nend\nrule\ns: NUMBER ID IF #{action}\nend\n"
  end

  def symbols(source, type)
    found = warnings(source).reject { |warning| warning[:type] == :unemitted_terminal }
    assert(found.all? { |warning| warning[:type] == type })
    found.map { |warning| warning[:symbol] }
  end

  def warnings(source)
    grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "p.y").parse).normalize
    Ibex::Codegen::ActionSyntax.warnings(grammar)
  end
end
