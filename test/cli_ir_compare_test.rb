# frozen_string_literal: true

require_relative "test_helper"
require "stringio"
require "tmpdir"

class CLIIRCompareTest < Minitest::Test
  BEFORE = <<~GRAMMAR
    class P
    pragma extended
    token A B
    lexer
      A /a/
      B /b/
      state S do
        A /x/
      end
    end
    rule
    s: s s | A
    t: B
    end
  GRAMMAR
  AFTER = <<~GRAMMAR
    class P
    pragma extended
    token A C
    lexer
      A /a/i
      C /(c+)+/
      state T do
        A /x/
      end
    end
    rule
    s: A s | A | C
    end
  GRAMMAR

  def test_grammars_and_automata_list_what_changed
    grammar = {
      "kind" => "grammar",
      "symbols" => { "added" => ["C"], "removed" => %w[B t] },
      "productions" => {
        "added" => ["s -> A s", "s -> C"], "removed" => ["s -> s s", "t -> B"], "count" => change(3, 3)
      },
      "warnings" => change(2, 1)
    }
    assert_equal grammar, compare("grammar-ir")
    assert_equal(
      {
        "kind" => "automaton", "algorithm" => { "before" => "lalr1", "after" => "lalr1" },
        "states" => change(4, 5), "transitions" => change(6, 6),
        "conflicts" => { "sr" => change(1, 0), "resolved_sr" => change(0, 0), "rr" => change(0, 0) },
        "grammar" => grammar
      }, compare("automaton-ir")
    )
  end

  def test_lexers_list_the_changed_rules_and_states
    assert_equal(
      {
        "kind" => "lexer", "states" => { "added" => ["T"], "removed" => ["S"] },
        "rules" => {
          "added" => [["INITIAL", "token", "A", "a", "i"], ["INITIAL", "token", "C", "(c+)+", ""],
                      ["T", "token", "A", "x", ""]],
          "removed" => [["INITIAL", "token", "A", "a", ""], ["INITIAL", "token", "B", "b", ""],
                        ["S", "token", "A", "x", ""]],
          "count" => change(3, 3)
        },
        "warnings" => change(0, 1)
      }, compare("lexer-ir")
    )
  end

  def test_different_kinds_and_other_numbers_of_files_are_rejected
    Dir.mktmpdir do |directory|
      grammar = emit(directory, "grammar-ir", BEFORE)
      automaton = emit(directory, "automaton-ir", BEFORE)
      assert_equal [1, "", "(cli):1:1: cannot compare different IR kinds\n"], run_cli("compare", grammar, automaton)
      [[], [grammar], [grammar] * 3].each do |files|
        assert_equal [1, "", "(cli):1:1: compare requires exactly two IR files\n"], run_cli("compare", *files)
      end
    end
    assert_equal [0, "Usage: ibex compare BEFORE_IR AFTER_IR\n", ""], run_cli("compare", "--help")
  end

  private

  def change(before, after) = { "before" => before, "after" => after, "delta" => after - before }

  def compare(format)
    Dir.mktmpdir do |directory|
      files = [BEFORE, AFTER].map { |source| emit(directory, format, source) }
      status, output, errors = run_cli("compare", *files)
      assert_equal [0, ""], [status, errors]
      JSON.parse(output)
    end
  end

  def emit(directory, format, source)
    grammar = File.join(directory, "#{source.hash}.y")
    File.write(grammar, source)
    path = "#{grammar}.#{format}.json"
    assert_equal 0, run_cli("--emit=#{format}", "-o", path, grammar).first
    path
  end

  def run_cli(*arguments)
    streams = [StringIO.new, StringIO.new]
    status = Ibex::CLI.start(arguments, stdout: streams[0], stderr: streams[1])
    [status, *streams.map(&:string)]
  end
end
