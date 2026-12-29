# frozen_string_literal: true

require_relative "../test_helper"
require "json"
require "stringio"
require "tmpdir"

class ImpactGatesTest < Minitest::Test
  BASE = "s: t B\nt: A { x }"
  CHANGES = {
    "s: t B\nt: A { y }" => [],
    "s: t B\nt: A A { x }" => %w[action_arity],
    "s: t B\nt: C { x }" => %w[first_change],
    "s: t C\nt: A { x }" => %w[follow_change],
    "s: t B\nt: { x }" => %w[nullable_change first_change action_arity],
    "s: t B\nt: A { x }\nu: C" => %w[unreachable first_change],
    "s: t B | v B\nt: A { x }\nv: A" => %w[new_conflict first_change follow_change]
  }.freeze

  def test_each_gate_fails_only_for_its_change
    Dir.mktmpdir("ibex-impact-gates") do |directory|
      before = write(directory, "before.y", BASE)
      CHANGES.each_with_index do |(rules, expected), index|
        after = write(directory, "after-#{index}.y", rules)
        failing = Ibex::Impact::Severity::FAIL_ON.select { |gate| status("--fail-on=#{gate}", before, after) == 1 }

        assert_equal expected.sort, failing.sort, rules
        assert_equal 0, status(before, after)
        assert_equal expected.empty? ? 0 : 1, status("--fail-on=action_arity,#{expected.first}", before, after)
      end
    end
  end

  def test_a_baseline_keeps_a_conflict_when_another_rule_gets_an_optional_item
    Dir.mktmpdir("ibex-impact-gates") do |directory|
      before = write(directory, "before.y", "s: a b\na: X\nb: b b | (Y | Z Y)+", pragma: "pragma extended\n")
      after = write(directory, "after.y", "s: a b\na: X W?\nb: b b | (Y | Z Y)+", pragma: "pragma extended\n")
      baseline = "--baseline=#{File.join(directory, 'baseline.json')}"

      assert_equal 1, status("--fail-on=new_conflict", baseline, "--symbol=b", before)
      assert_equal 0, status(baseline, "--update-baseline", "--symbol=b", before)
      assert_equal 0, status("--fail-on=new_conflict", baseline, "--symbol=b", after)
      assert_equal 0, status("--fail-on=new_conflict", before, after)
    end
  end

  def test_one_grammar_fails_when_the_change_can_reach_a_symbol
    Dir.mktmpdir("ibex-impact-gates") do |directory|
      grammar = write(directory, "grammar.y", BASE)
      gates = Ibex::Impact::Severity::FAIL_ON

      assert_equal(%w[first_change], gates.select { |gate| status("--symbol=t", "--fail-on=#{gate}", grammar) == 1 })
    end
  end

  private

  def write(directory, name, rules, pragma: "")
    source = "class P\n#{pragma}token A B C\nrule\n#{rules}\nend\n"
    File.join(directory, name).tap { |path| File.write(path, source) }
  end

  def status(*arguments)
    Ibex::CLI.start(["impact", *arguments], stdout: StringIO.new, stderr: StringIO.new)
  end
end
