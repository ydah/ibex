# frozen_string_literal: true

require_relative "test_helper"

class MetricsDiffTest < Minitest::Test
  def test_metrics_report_deterministic_grammar_and_automaton_counts
    automaton = build(<<~GRAMMAR)
      class Recursive
      pragma extended
      rule
      start: a
      a: b
       | TOKEN
       | %empty
      b: a
      end
    GRAMMAR

    report = Ibex::Metrics.new(automaton).to_h

    assert_equal "metrics", report.fetch(:ibex_report)
    assert_equal 5, report.dig(:grammar, :alternatives)
    assert_equal 1, report.dig(:grammar, :epsilon_productions)
    assert_equal %w[a b], report.dig(:grammar, :recursive_nonterminals)
    assert_equal 2, report.dig(:grammar, :recursion_component_depth)
    assert_operator report.dig(:automaton, :states), :>, 0
  end

  def test_diff_classifies_added_removed_and_changed_rules
    before = build(<<~GRAMMAR)
      class Before
      rule
      start: alpha
      alpha: A
      legacy: OLD
      end
    GRAMMAR
    after = build(<<~GRAMMAR)
      class After
      rule
      start: alpha
           | beta
      alpha: B
      beta: NEW
      end
    GRAMMAR

    report = Ibex::Diff.new(before, after).to_h
    rules = report.fetch(:rules)

    assert_includes rules.fetch(:added).map { |item| item.fetch(:id) }, "beta"
    assert_includes rules.fetch(:removed).map { |item| item.fetch(:id) }, "legacy"
    assert_includes rules.fetch(:changed).map { |item| item.fetch(:id) }, "alpha"
    assert_equal 1, report.dig(:metrics, :productions, :delta)
  end

  def test_diff_ignores_the_numbers_of_added_nonterminals
    source = "s: a b c\na: X%s\nb: b b | (Y | Z Y)+ { 1 } Q\nc: Y* | Y*"
    before = format(source, "")

    assert_equal [%w[$optional_1 $star_2], [], ["a"]], rule_changes(before, format(source, " W? Y*"))
    assert_equal [[], [], ["$group_1"]], rule_changes(before, before.sub("Z Y", "Z Z"))
    assert_equal [[], ["$optional_1(old)"], ["a"]], rule_changes("s: a b\na: X W?\nb: Z?", "s: a b\na: X\nb: Z?")
  end

  def test_diff_identifies_a_conflict_and_a_duplicate_by_their_rules
    source = "s: a b c\na: X%s\nb: b b | (Y | Z Y)+\nc: Q | Q"
    before, after = ["", " W?"].map { |item| extended(format(source, item)) }
    report = Ibex::Diff.new(before, after).to_h

    assert_empty report.fetch(:conflicts).values.flatten + report.fetch(:warnings).values.flatten
    added = Ibex::Diff.new(extended("s: Q"), before).to_h
    assert_includes added.dig(:conflicts, :added).map { |item| item.fetch(:id) },
                    "shift_reduce:Y:b->$plus($group(Y | Z Y))"
    assert_includes added.dig(:warnings, :added).map { |item| item.fetch(:id) }, "duplicate_production:c->Q:c->Q"
  end

  def test_added_nonterminals_with_many_or_nested_alternatives_are_compared
    rules = ["s: r1(A)", *(1..60).map { |index| "r#{index}(X): r#{index + 1}(X) r#{index + 1}(X)" }, "r61(X): X"]
    deep = "s: #{'(' * 128}A#{')' * 128}"
    [rules.join("\n"), deep].each do |body|
      assert_equal [[], [], []], rule_changes(body, body)
    end
  end

  def test_diff_reports_another_start_symbol
    rules = "rule\nfirst: A second | B\nsecond: C first | D\nend\n"
    changed = changes("class P\nstart first\n#{rules}", "class P\nstart second\n#{rules}", :symbols)

    assert_equal(%w[first second], changed.map { |item| item.fetch(:id) })
    assert_equal([[1, nil], [nil, 1]], changed.map { |item| [item.dig(:before, :start), item.dig(:after, :start)] })
  end

  def test_diff_reports_another_winner_of_a_reduce_reduce_conflict
    before = "class P\nrule\nstart: a | b\na: X\nb: X\nend\n"
    winners = changes(before, "class P\nrule\nstart: a | b\nb: X\na: X\nend\n", :conflicts).map do |item|
      [item.fetch(:before), item.fetch(:after)].map { |resolutions| resolutions.first.fetch(:chose) }
    end

    assert_equal [["a->X", "b->X"]], winners
    assert_empty changes(before, "class P\nrule\nstart: a | b | Y\na: X\nb: X\nend\n", :conflicts)
  end

  def test_diff_is_deterministic
    before = build("class P\nrule\nstart: A\nend\n")
    after = build("class P\nrule\nstart: A | B\nend\n")

    assert_equal Ibex::Diff.new(before, after).to_h, Ibex::Diff.new(before, after).to_h
  end

  private

  def changes(before, after, section)
    Ibex::Diff.new(build(before), build(after)).to_h.fetch(section).fetch(:changed)
  end

  def extended(rules)
    build("class P\npragma extended\nrule\n#{rules}\nend\n")
  end

  def rule_changes(before, after)
    rules = Ibex::Diff.new(extended(before), extended(after)).to_h.fetch(:rules)
    rules.values_at(:added, :removed, :changed).map { |items| items.map { |item| item.fetch(:id) } }
  end

  def build(source)
    ast = Ibex::Frontend::Parser.new(source, file: "analysis.y", mode: :extended).parse
    grammar = Ibex::Normalizer.new(ast, mode: :extended).normalize
    Ibex::LALR::Builder.new(grammar).build
  end
end
