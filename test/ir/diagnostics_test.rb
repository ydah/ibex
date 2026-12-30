# frozen_string_literal: true

require_relative "../test_helper"

class DiagnosticsTest < Minitest::Test
  def test_warns_about_unused_precedence_and_declared_but_unreachable_terminals
    grammar = normalize(<<~GRAMMAR)
      class P
      token LIVE DEAD
      preclow
      left UNUSED_PRECEDENCE
      right USED_PRECEDENCE
      prechigh
      rule
      start: LIVE = USED_PRECEDENCE
      dead: DEAD
      end
    GRAMMAR

    unused_precedence = grammar.warnings.find { |warning| warning[:type] == :unused_precedence }
    assert_equal "UNUSED_PRECEDENCE", unused_precedence[:symbol]
    assert_equal 4, unused_precedence.dig(:loc, :line)

    unreachable_terminal = grammar.warnings.find { |warning| warning[:type] == :unreachable_terminal }
    assert_equal "DEAD", unreachable_terminal[:symbol]
    assert_equal 2, unreachable_terminal.dig(:loc, :line)
    refute(grammar.warnings.any? do |warning|
      warning[:type] == :unused_terminal && warning[:symbol] == "DEAD"
    end)
    refute(grammar.warnings.any? do |warning|
      warning[:type] == :unused_precedence && warning[:symbol] == "USED_PRECEDENCE"
    end)

    dumped = Ibex::IR::Serialize.dump(grammar)
    assert_equal dumped, Ibex::IR::Serialize.dump(Ibex::IR::Serialize.load(dumped))
  end

  def test_precedence_symbol_used_in_a_rhs_is_not_reported_as_unused
    grammar = normalize(<<~GRAMMAR)
      class P
      preclow
      left '+'
      prechigh
      rule
      expression: expression '+' expression | NUMBER
      end
    GRAMMAR

    refute(grammar.warnings.any? { |warning| warning[:type] == :unused_precedence })
  end

  def test_warns_about_reads_of_values_that_no_symbol_fills
    grammar = normalize(<<~'GRAMMAR')
      class P
      rule
      start: A B { result = val[2] }
           | A { val[1] } B {
               result = [val[2], val[-3],
                         val[3], val[-4]]
             }
           | { val[0] }
           | B { result = "#{val[1]}" }
      end
    GRAMMAR

    warnings = grammar.warnings.select { |warning| warning[:type] == :missing_value }
    found = warnings.map { |warning| [warning[:symbol], *warning[:loc].values_at(:line, :column)] }
    sorted = found.sort_by { |read| read.drop(1) }
    assert_equal [["val[2]", 3, 23], ["val[1]", 4, 12], ["val[3]", 6, 20], ["val[-4]", 6, 28], ["val[0]", 8, 10],
                  ["val[1]", 9, 24]], sorted
  end

  def test_does_not_warn_about_other_uses_of_val
    grammar = normalize(<<~GRAMMAR)
      class P
      rule
      start: A { result = "val[7]" # val[8]
               }
           | B { val = [1, 2, 3]; result = val[2] }
           | A A { result = node.val[4] + node&.val[5] }
           | B B { rows.each { |val| val[6] } }
           | A B { result = val[index] }
      end
    GRAMMAR

    refute(grammar.warnings.any? { |warning| warning[:type] == :missing_value })
  end

  def test_warns_about_a_conversion_that_names_no_terminal
    grammar = normalize(<<~GRAMMAR)
      class P
      token NUMBER OTHER
      convert
        NUMBER ':n'
        NUMBR ':x'
        '+' ':plus'
        "-" ':minus'
        '*' ':times'
        start ':y'
        OTHER ':z'
      end
      rule
      start: NUMBER '+' '-'
      end
    GRAMMAR
    warnings = grammar.warnings.select { |warning| warning[:type] == :unused_conversion }

    assert_equal([[5, "NUMBR; did you mean NUMBER?"], [8, "'*'"], [9, "start"]],
                 warnings.map { |warning| [warning[:loc][:line], warning[:symbol]] })
    assert_equal grammar.to_h, Ibex::IR::Serialize.load(Ibex::IR::Serialize.dump(grammar)).to_h
    assert_instance_of Ibex::IR::Grammar, Ibex::IR::Validator.validate(Ibex::IR::Serialize.dump(grammar))
  end

  private

  def normalize(source)
    ast = Ibex::Frontend::Parser.new(source, file: "diagnostics.y").parse
    Ibex::Normalizer.new(ast).normalize
  end
end
