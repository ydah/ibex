# frozen_string_literal: true

require_relative "test_helper"

class FixLimitsTest < Minitest::Test
  SOURCE = <<~GRAMMAR
    class Ambiguous
    pragma extended
    expect 1
    rule
    start: expr
    expr: expr PLUS expr
        | NUM
    end
  GRAMMAR

  def test_the_limits_of_candidates_and_builds_are_inclusive
    inputs = build(SOURCE)
    count = new_fixer(*inputs).run.fetch(:candidate_space).each_value.sum { |category| category.fetch(:enumerated) }

    { max_candidates: "candidate_enumeration", max_builds: "builds" }.each do |limit, phase|
      assert_equal "proposals_found", new_fixer(*inputs, limit => count).run.fetch(:result)
      error = assert_raises(Ibex::Fix::BudgetExceeded) { new_fixer(*inputs, limit => count - 1).run }
      assert_equal phase, error.details.fetch(:phase)
    end
  end

  def test_each_limit_must_be_positive
    inputs = build(SOURCE)
    %i[max_candidates max_builds equiv_max_tokens equiv_max_configurations equiv_samples
       verify_max_states verify_max_items].each do |limit|
      error = assert_raises(ArgumentError) { new_fixer(*inputs, limit => 0) }
      assert_equal "#{limit} must be positive", error.message
    end
  end

  def test_an_incomplete_import_gets_no_repairs
    source = "# #{Ibex::BisonImport::STRUCTURAL_STATUS_MARKER}: incomplete\n#{SOURCE}"

    error = assert_raises(Ibex::Error) { new_fixer(*build(source), source: source) }
    assert_includes error.message, "structurally incomplete Bison import"
  end

  def test_the_target_is_the_requested_conflict
    source = "class P\npragma extended\nrule\ns: a | b\na: a X a | N\nb: b Y b @node Pair(l, o, r) | M\nend\n"
    grammar, automaton = build(source)
    states = automaton.states.select { |state| state.conflicts.any? }
    { "X" => 1, "Y" => 0 }.each_with_index do |(symbol, overrides), index|
      [states[index].id, *(nil if index.zero?)].each do |state|
        report = new_fixer(grammar, automaton, source: source, state: state).run
        assert_equal [states[index].id, symbol], report.fetch(:target).values_at(:state, :symbol)
        assert_equal overrides, report.dig(:candidate_space, "precedence_override", :enumerated)
        assert_category_counts report
      end
    end

    error = assert_raises(Ibex::Error) { new_fixer(grammar, automaton, source: source, state: 0).run }
    assert_includes error.message, "no unresolved conflict"
  end

  def test_the_reasons_of_rejected_candidates
    { "a: b a | Z | X\nb: Z | Z | Y" => %w[mechanical_rewrite other_conflicts_increased],
      "a: X | X | X\nb: Z | Z | Y" => %w[mechanical_rewrite conflict_count_did_not_decrease],
      "a: Z | b b | X\nb: b a | Z | Y" => %w[algorithm_change conflict_count_did_not_decrease],
      "a: Y | b X b | X\nb: a Y | Z a a | Y" => %w[algorithm_change
                                                   conflict_expectation_mismatch] }.each do |rules, expected|
      source = "class P\npragma extended\nrule\ns: a\n#{rules}\nend\n"
      report = new_fixer(*build(source), source: source).run

      assert_includes report.fetch(:rejections).map { |entry| entry.values_at(:category, :reason) }, expected, rules
      assert_category_counts report
    end
  end

  def test_message_catalog_impact_excludes_what_the_original_already_lacks
    grammar, automaton = build(SOURCE)
    entries = Ibex::ErrorMessages.render(automaton).split(/(?=^sentence: )/)
    entries.delete_at(2)
    catalog = Ibex::ErrorMessages.parse("#{entries.join}sentence: NUM NUM NUM\n## E0009\n| Never here.\nend\n",
                                        file: "ambiguous.messages")
    original = Ibex::ErrorMessages.update(automaton, existing: catalog)
    assert_equal([1, 1], [original.uncovered.length, original.unreachable.length])

    impact = new_fixer(grammar, automaton, messages: catalog).run
                                                             .dig(:proposals, 0, :side_effects, :message_catalog)

    assert_equal({ status: "evaluated", file: "(messages)", moved: [], uncovered: [], unreachable: [] }, impact)
  end

  private

  def assert_category_counts(report)
    report.fetch(:candidate_space).each do |category, counts|
      rejected, safe = %i[rejections proposals].map do |key|
        report.fetch(key).count { |entry| entry.fetch(:category) == category }
      end
      assert_equal({ enumerated: rejected + safe, rejected: rejected, safe: safe }, counts, category)
    end
  end

  def new_fixer(grammar, automaton, source: SOURCE, **options)
    Ibex::Fix.new(
      source,
      file: "ambiguous.y", grammar: grammar, automaton: automaton,
      algorithm: :lalr, mode: :extended,
      equiv_samples: 10, equiv_max_tokens: 6, equiv_max_configurations: 1_000, **options
    )
  end

  def build(source)
    ast = Ibex::Frontend::Parser.new(source, file: "ambiguous.y", mode: :extended).parse
    grammar = Ibex::Normalizer.new(ast, mode: :extended).normalize
    [grammar, Ibex::LALR::Builder.new(grammar).build]
  end
end
