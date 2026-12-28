# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/lalr/reduction_loop"
require "stringio"
require "tempfile"

class ReductionLoopTest < Minitest::Test
  OPTIONS = "class P\nrule\ns: opts tail\nopts: | opts opt\nopt: 'o' |\ntail: 'x' |\nend\n"

  def test_finds_an_input_on_which_the_parser_never_stops
    assert_equal ["opts", ["$eof"]], loop_in(OPTIONS)
    assert_equal ["a", ["X", "$eof"]], loop_in("class P\nstart s\nrule\na: a | X\ns: a\nend\n")
  end

  def test_follows_reductions_that_do_not_read_the_next_token
    source = "class P\nrule\ns: s s | b\na: X X s | b Y a\nb:\nend\n"

    assert_equal ["s", ["Y"]], loop_in(source, algorithm: :slr)
  end

  def test_follows_the_parser_through_error_recovery
    source = "class P\ntoken B D\nrule\ns: s s error | B | s | t\nt:\nend\n"

    assert_equal ["s", ["D"]], loop_in(source)
    assert_nil loop_in("class P\nrule\ns: | s item\nitem: X ';' | error ';' | X\nend\n")
    assert_nil loop_in("class P\nrule\ns: e | error\ne: e '+' e | N\nend\n")
  end

  def test_finds_a_loop_that_only_an_unknown_token_starts
    source = "class P\nrule\ns: b Y error |\na: Y Y | error\nb: b s | b b a |\nend\n"

    assert_equal ["s", ["(unknown token)"]], loop_in(source)
  end

  def test_accepts_conflicts_that_always_read_the_next_token
    assert_nil loop_in("class P\nrule\ns: list 'x'\nlist: | list opt\nopt: | 'o'\nend\n")
    assert_nil loop_in("class P\nrule\ns: IF s | IF s ELSE s | X\nend\n")
    assert_nil loop_in("class P\nrule\ne: e '+' e | N\nend\n")
  end

  def test_command_reports_the_rule_and_the_input
    Tempfile.create(["options", ".y"]) do |file|
      file.write(OPTIONS)
      file.flush
      errors = StringIO.new
      status = Ibex::CLI.start(["--emit=automaton-ir", file.path], stdout: StringIO.new, stderr: errors)

      assert_equal 0, status
      assert_includes errors.string, "#{file.path}:4:9: the parser never stops on the input $eof; " \
                                     "it repeats this rule of opts without reading a token"
    end
  end

  private

  def loop_in(source, algorithm: :lalr)
    grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "p.y").parse).normalize
    found = Ibex::LALR::ReductionLoop.new(Ibex::LALR::Builder.new(grammar, algorithm: algorithm).build).call
    found && [grammar.symbol_by_id(found[:production].lhs).name, found[:tokens]]
  end
end
