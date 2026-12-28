# frozen_string_literal: true

require_relative "../test_helper"

# Each slot is a part of a grammar, first as it should be and then with errors. Two parts with errors must be reported
# exactly as they are when each is the only wrong part.
class FrontendDiagnosticCombinationsTest < Minitest::Test
  SYMBOL = "expected a grammar symbol, got )"
  SLOTS = [
    ["token A B", ["token 1", 1, 7, "expected rule, got 1"],
     ["token : A", 1, 7, "expected rule, got :; write `rule` before the first rule"]],
    ["prechigh\n left A\npreclow",
     ["prechigh\n left :\npreclow", 2, 7,
      "expected a precedence symbol or preclow, got :; write `preclow` before `rule`"],
     ["prechigh\n A left\npreclow", 2, 2, "expected left or right or nonassoc or precedence, got A"]],
    ["preclow\n left A\nprechigh",
     ["preclow\n A left\nprechigh", 2, 2, "expected left or right or nonassoc or precedence, got A"]],
    ["convert\n A 'x'\nend", ["convert\n : 'x'\nend", 2, 2, "expected end, got :"]],
    ["expect 0", ["expect A", 1, 8, "expected integer, got A"], ["expect :", 1, 8, "expected integer, got :"]],
    ["options no_result_var", ["options :", 1, 9, "expected rule, got :; write `rule` before the first rule"]],
    ["start s", ["start 1", 1, 7, "expected a grammar symbol, got 1"],
     ["start |", 1, 7, "expected a grammar symbol, got |"]],
    ["rule"],
    ["s : A", ["s : )", 1, 5, SYMBOL]],
    ["  | B", ["  | )", 1, 5, SYMBOL], ["  | = )", 1, 7, SYMBOL]],
    ["  | s B", ["  | A = = B", 1, 9, "expected a grammar symbol or an action, got ="]],
    ["t : A | B", ["t : A | )", 1, 9, SYMBOL], ["t : | )", 1, 7, SYMBOL]],
    ["u : A\n | t", ["u : )\n | t", 1, 5, SYMBOL], ["u : A\n | )", 2, 4, SYMBOL]],
    ["end"]
  ].freeze
  GROUP = ["t : ( A | B )", ["t : ( A | ) )", 1, 13, SYMBOL], ["t : ( A | ( B ) ) ) | A", 1, 19, SYMBOL]].freeze

  def test_every_pair_of_errors_in_a_racc_grammar
    check_pairs(SLOTS, "class P\n", :default)
  end

  def test_every_pair_of_errors_with_groups
    slots = SLOTS.map { |slot| slot.first == "t : A | B" ? GROUP : slot }
    check_pairs(slots, "class P\n", :extended)
    check_pairs(slots, "class P\npragma extended\n", :default)
  end

  def test_an_error_does_not_hide_the_end_or_the_rules
    { "t : )" => [3, 5, SYMBOL], "t : A )" => [3, 7, SYMBOL], "t ) : A" => [3, 3, "expected :, got )"],
      "" => [4, 1, "expected at least one rule, got end"] }.each do |rule, expected|
      assert_equal [expected], diagnose("class P\nrule\n#{rule}\nend\n", :default), rule
    end
    assert_equal [[3, 5, "unterminated EBNF group"]], diagnose("class P\nrule\nt : ( A\nend\n", :extended)
    assert_equal [[3, 5, "unterminated EBNF group"]], diagnose("class P\nrule\nt : ( A\nu : A\nend\n", :extended)
  end

  def test_a_rule_can_start_to_the_right_of_the_first_rule
    bad = "expected a grammar symbol, got )"
    source = "class P\nrule\n  s : A ) x : A\n    t : ) | B\n    u:A\n    v:) | A\nend\n"

    assert_equal [[3, 9, bad], [4, 9, bad], [6, 7, bad]], diagnose(source, :default)
    # An extended grammar reads the names in deeper columns as references.
    source = "class P\npragma extended\nrule\ns : A\n | t : ) u : B\nv : ) end\n"
    assert_equal [[5, 8, bad], [6, 5, bad]], diagnose(source, :default)
    assert_equal [[4, 8, bad], [5, 5, bad]], diagnose(source.sub("pragma extended\n", ""), :extended)
  end

  def test_an_incomplete_grammar
    assert_equal [[1, 1, "expected class, got eof"]], diagnose("", :default)
    assert_equal [[2, 1, "expected rule, got eof"]], diagnose("class P\n", :default)
    assert_equal [[3, 5, "expected a grammar symbol, got )"], [5, 1, "expected end, got eof"]],
                 diagnose("class P\nrule\ns : ) | A\nt : B\n", :default)
  end

  def test_a_missing_end_that_hides_the_rest_is_one_error
    { "t : A { foo(" => "7: unterminated action", "t : A { 'x" => "9: unterminated ' string in action",
      "t : 'A" => "5: unterminated quoted token", "/* t : A" => "1: unterminated block comment" }.each do |rule, error|
      column, message = error.split(": ", 2)
      assert_equal [[3, column.to_i, message]], diagnose("class P\nrule\n#{rule}\nend\n", :default), rule
    end
    assert_equal [[4, 1, 'unexpected character "["'], [4, 2, "expected end, got eof"]],
                 diagnose("class P\nrule\nt : A\n[", :default)
  end

  def test_the_word_after_an_unreadable_character_is_not_another_error
    assert_equal [[2, 1, 'unexpected character "%"']], diagnose("class P\n%unknown a\nrule\nt : A\nend\n", :default)
    assert_equal [[3, 7, 'unexpected character "["'], [3, 9, "expected a grammar symbol, got )"]],
                 diagnose("class P\nrule\nt : A [ )\nend\n", :default)
  end

  private

  def check_pairs(slots, header, mode)
    assert_empty diagnose(header + slots.map(&:first).join("\n"), mode)
    errors = slots.each_with_index.flat_map { |slot, index| slot.drop(1).map { |error| [index, error] } }
    errors.combination(1).each { |chosen| check(slots, header, mode, chosen) }
    errors.combination(2).each { |chosen| check(slots, header, mode, chosen) if chosen.map(&:first).uniq.length == 2 }
  end

  def check(slots, header, mode, chosen)
    parts = slots.map(&:first)
    chosen.each { |index, error| parts[index] = error.first }
    expected = chosen.map do |index, (_source, line, column, message)|
      [header.count("\n") + parts.take(index).sum { |part| part.lines.length } + line, column, message]
    end
    source = header + parts.join("\n")

    assert_equal expected, diagnose("#{source}\n", mode), source
  end

  def diagnose(source, mode)
    result = Ibex::Frontend::Parser.new(source, file: "g.y", mode: mode).parse_with_diagnostics(max_diagnostics: 20)
    result.diagnostics.map { |entry| [entry.location.line, entry.location.column, entry.message] }
  end
end
