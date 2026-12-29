# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/verify"

# Checks which inputs the bounded comparison with canonical LR(1) reads, and what it reports.
class LanguageWitnessTest < Minitest::Test
  Witness = Ibex::Verify::LanguageWitness

  # Two tokens give 1, 2, and 4 inputs of the lengths 0, 1, and 2.
  def test_every_input_up_to_the_length_limit_is_read_once
    [[0, 1], [1, 3], [2, 7], [3, 15]].each do |length, cases|
      result = verify("s: A | B", max_tokens: length, max_cases: cases)
      assert_predicate result, :ok?
      assert_equal [cases, false, length, cases],
                   [result.explored, result.truncated, result.max_tokens, result.max_cases]
    end
  end

  def test_a_comparison_that_stops_early_is_not_a_success
    result = verify("s: A | B", max_tokens: 2, max_cases: 6)

    refute_predicate result, :ok?
    assert_empty result.differences
    assert_equal [6, true], [result.explored, result.truncated]
  end

  def test_the_first_and_shortest_difference_of_each_entry_is_reported
    result = verify("s: A | B B\nt: B | A A", "s: A | B B A\nt: B | B A A", starts: "start s t\n")

    refute_predicate result, :ok?
    refute result.truncated
    assert_equal [["s", %w[B B], :accepted, :error], ["t", %w[A A], :accepted, :error]], differences(result)
  end

  def test_an_entry_that_the_target_does_not_have_is_reported
    result = Witness.new(build("s: A\nt: B", "start s t\n").grammar, build("s: A\nt: B", "start s\n")).verify

    assert_equal [["t", [], :error, :missing_entry]], differences(result)
  end

  def test_limits_are_checked
    [{ max_tokens: -1 }, { max_cases: 0 }].each do |limits|
      assert_raises(ArgumentError, limits.inspect) { verify("s: A", **limits) }
    end
  end

  private

  def differences(result)
    result.differences.map { |found| [found.entry, found.tokens, found.canonical, found.target] }
  end

  def verify(rules, target = rules, starts: "", **limits)
    Witness.new(build(rules, starts).grammar, build(target, starts), **limits).verify
  end

  def build(rules, starts)
    source = "class P\npragma extended\ntoken A B\n#{starts}rule\n#{rules}\nend\n"
    ast = Ibex::Frontend::Parser.new(source, file: "witness.y").parse
    Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
  end
end
