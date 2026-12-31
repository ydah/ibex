# frozen_string_literal: true

require_relative "test_helper"

class TerminalSpellingTest < Minitest::Test
  SOURCE = <<~'GRAMMAR'
    class P
    pragma extended
    token NUMBER PLUS
    display NUMBER "digits"
    start prog expr
    rule
    prog: expr ";" | '\n' | "\n"
    expr: expr "+" expr | NUMBER | PLUS
    end
  GRAMMAR

  def test_a_literal_is_found_without_its_quotes_or_with_other_quotes
    simulator = Ibex::TableSimulation::Simulator.new(automaton)
    [";", "';'", '";"'].each do |spelling|
      result = simulator.simulate(["NUMBER", spelling])

      assert_equal [["NUMBER", '";"'], :accepted], [result.tokens, result.status], spelling
      assert_equal '";"', Ibex::Codegen::Explain.new(automaton, token: spelling).to_h.dig(:selectors, :token, :name)
    end
  end

  def test_an_unknown_name_gets_a_similar_name
    { "NUMBR" => "; did you mean `NUMBER`?", "digit" => "; did you mean `digits`?",
      "'NUMBER'" => "; did you mean `NUMBER`?", '\n' => "", "*" => "" }.each do |spelling, hint|
      error = assert_raises(Ibex::Error) { Ibex::TableSimulation::Simulator.new(automaton).simulate([spelling]) }

      assert_equal "(debug):1:1: unknown terminal #{spelling.inspect}#{hint}", error.message
    end
    error = assert_raises(Ibex::Error) { Ibex::Codegen::Explain.new(automaton, token: "NUMBR") }
    assert_equal '(cli):1:1: unknown token "NUMBR"; did you mean `NUMBER`?', error.message
  end

  def test_an_unknown_nonterminal_gets_a_similar_name
    grammar = automaton.grammar
    start = assert_raises(ArgumentError) { Ibex::TableSimulation::Simulator.new(automaton, entry: "exp") }
    fuzz = assert_raises(Ibex::Error) { Ibex::Fuzz.new(grammar, start: "exp") }
    impact = assert_raises(Ibex::Error) { Ibex::Impact::Seeds.new(grammar, ["exp"]) }

    assert_equal ["unknown start symbol exp; did you mean `expr`?",
                  "(fuzz):1:1: unknown start symbol exp; did you mean `expr`?",
                  "(impact):1:1: unknown symbol exp; did you mean `expr`?"], [start, fuzz, impact].map(&:message)
  end

  private

  def automaton
    ast = Ibex::Frontend::Parser.new(SOURCE, file: "p.y").parse
    Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
  end
end
