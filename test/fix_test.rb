# frozen_string_literal: true

require_relative "test_helper"

class FixTest < Minitest::Test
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

  def test_only_candidates_passing_all_three_safety_conditions_are_proposed
    grammar, automaton = build(SOURCE)
    fixer = new_fixer(grammar, automaton)

    report = fixer.run

    assert_equal "proposals_found", report.fetch(:result)
    assert_equal Ibex::Fix::CATEGORIES.sort, report.fetch(:candidate_space).keys.sort
    assert_equal(["declare right precedence for PLUS"],
                 report.fetch(:proposals).map { |proposal| proposal.fetch(:description) })
    report.fetch(:proposals).each do |proposal|
      assert_equal "no_difference_within_bounds", proposal.dig(:equivalence, :result)
      assert_equal 1, proposal.dig(:side_effects, :removed_conflicts)
      assert_includes proposal.fetch(:unified_diff), "expect 0"
    end
    assert_includes report.fetch(:rejections).map { |entry| entry.fetch(:reason) },
                    "bounded_language_or_tree_difference"
  end

  def test_non_repairs_are_reported_only_as_advice
    grammar, automaton = build(SOURCE)
    report = new_fixer(grammar, automaton).run

    categories = report.fetch(:advice).map { |entry| entry.fetch(:category) }
    assert_equal Ibex::Fix::ADVICE_CATEGORIES, categories
    assert(report.fetch(:advice).all? { |entry| entry.fetch(:statement) == Ibex::Fix::ADVICE_STATEMENT })
    expectation, recovery = report.fetch(:advice)
    assert_equal false, expectation.fetch(:source_change)
    assert_nil expectation.fetch(:unified_diff)
    assert_equal true, recovery.fetch(:source_change)
    assert_includes recovery.fetch(:unified_diff), "%on_error_reduce"
    refute(report.fetch(:rejections).any? do |entry|
      Ibex::Fix::ADVICE_CATEGORIES.include?(entry.fetch(:category))
    end)
  end

  def test_every_proposed_source_rebuilds_without_the_target_conflict
    grammar, automaton = build(SOURCE)
    fixer = new_fixer(grammar, automaton)
    report = fixer.run

    report.fetch(:proposals).select { |proposal| proposal.fetch(:applyable) }.each do |proposal|
      _candidate_grammar, candidate = build(fixer.sources.fetch(proposal.fetch(:id)))

      assert_equal 0, candidate.conflict_summary.fetch(:sr)
      assert_equal true, candidate.conflict_summary.fetch(:expectation_met)
    end
  end

  def test_indented_declarations_are_repaired_in_place
    source = <<~GRAMMAR
      class Ambiguous
        pragma extended
        expect 1

        rule
          start: expr
          expr: expr PLUS expr
              | NUM
      end
      # one
      # two
      # three
      # four
    GRAMMAR
    grammar, automaton = build(source)

    proposal = new_fixer(grammar, automaton, source: source).run.fetch(:proposals).fetch(0)

    assert_equal <<~DIFF, proposal.fetch(:unified_diff)
      --- ambiguous.y
      +++ ambiguous.y
      @@ -1,7 +1,10 @@
       class Ambiguous
         pragma extended
      -  expect 1
      -
      +  expect 0
      +
      +preclow
      +  right PLUS
      +prechigh
         rule
           start: expr
           expr: expr PLUS expr
    DIFF
  end

  def test_dangling_else_gets_one_level_for_both_terminals
    source = "class Dangling\nrule\ns: IF e THEN s | IF e THEN s ELSE s | X\ne: N\nend\n"

    assert_equal ["declare right precedence for THEN and ELSE"], proposal_descriptions(source)
  end

  def test_repairs_extend_an_existing_precedence_table
    { "prechigh\n  left '*'\n  left '+'\npreclow\n" =>
        "prechigh\n  left '*'\n  left '+'\n  right THEN ELSE\npreclow\n",
      "preclow\n  left '+'\n  left '*'\nprechigh\n" =>
        "preclow\n  right THEN ELSE\n  left '+'\n  left '*'\nprechigh\n" }
      .each do |table, repaired|
      source = "class Dangling\n#{table}rule\ns: IF e THEN s | IF e THEN s ELSE s | X\ne: e '+' e | e '*' e | N\nend\n"
      fixer = new_fixer(*build(source), source: source)

      assert_equal(["FX001"], fixer.run.fetch(:proposals).map { |proposal| proposal.fetch(:id) })
      assert_includes fixer.sources.fetch("FX001"), repaired
    end
  end

  def test_a_rule_without_precedence_gets_a_level_below_the_declared_operators
    source = "class Unary\nprechigh\n  left '*'\n  left '+'\npreclow\nrule\n" \
             "e: e '+' e | e '*' e | MINUS e | N\nend\n"
    fixer = new_fixer(*build(source), source: source)
    report = fixer.run
    proposal = report.fetch(:proposals).fetch(0)

    assert_equal "declare left precedence for MINUS", proposal.fetch(:description)
    assert_equal 2, proposal.dig(:side_effects, :removed_conflicts)
    assert_includes fixer.sources.fetch("FX001"), "  left '+'\n  left MINUS\npreclow\n"
    refute_includes report.to_s, "precedence for '+'"
  end

  def test_repairs_that_remove_several_conflicts_expect_the_rest
    source = "class Operators\nrule\ne: e P e | e Q e | e R e | N\nend\n"
    fixer = new_fixer(*build(source), source: source, conflict_index: 1)

    proposal = fixer.run.fetch(:proposals).fetch(0)

    assert_equal "declare right precedence for P and Q", proposal.fetch(:description)
    assert_equal 4, proposal.dig(:side_effects, :removed_conflicts)
    _grammar, repaired = build(fixer.sources.fetch(proposal.fetch(:id)))
    assert_equal true, repaired.conflict_summary.fetch(:expectation_met)
  end

  def test_a_change_that_only_long_input_shows_is_not_proposed
    source = "class P\npragma extended\nrule\nstart: start AND start | A B C D\nend\n"

    assert_equal ["declare right precedence for AND"], proposal_descriptions(source)
  end

  def test_a_change_that_only_another_start_symbol_shows_is_not_proposed
    source = "class P\npragma extended\nstart word list\nrule\nword: A\nlist: list AND list | B\nend\n"

    assert_equal ["declare right precedence for AND"], proposal_descriptions(source)
  end

  def test_candidate_enumeration_budget_is_distinct
    grammar, automaton = build(SOURCE)

    error = assert_raises(Ibex::Fix::BudgetExceeded) do
      new_fixer(grammar, automaton, max_candidates: 1).run
    end

    assert_equal "candidate_enumeration", error.details.fetch(:phase)
  end

  def test_independent_verifier_budget_exhaustion_is_not_reported_as_a_rejection
    grammar, automaton = build(SOURCE)

    error = assert_raises(Ibex::Fix::BudgetExceeded) do
      new_fixer(grammar, automaton, verify_max_items: 1).run
    end

    assert_equal "candidate_evaluation", error.details.fetch(:phase)
    assert_includes error.details.fetch(:rejections).map { |entry| entry.fetch(:reason) },
                    "verification_budget_exhausted"
  end

  def test_the_original_and_each_candidate_are_verified_once
    grammar, automaton = build(SOURCE)
    verified = []
    verifier = Ibex::Verify::Verifier.method(:new)
    recorder = lambda do |input, **options|
      verified << input
      verifier.call(input, **options)
    end

    report = Ibex::Verify::Verifier.stub(:new, recorder) { new_fixer(grammar, automaton).run }

    refute_empty report.fetch(:proposals)
    assert_includes verified.map(&:object_id), automaton.object_id
    assert_equal verified.length, verified.uniq(&:object_id).length
  end

  def test_semantic_actions_are_not_executed
    source = SOURCE.sub("| NUM", '| NUM { raise "must not run" }')
    grammar, automaton = build(source)

    report = new_fixer(grammar, automaton, source: source).run

    assert_equal "proposals_found", report.fetch(:result)
  end

  def test_configured_message_catalog_impact_is_measured_against_the_original
    grammar, automaton = build(SOURCE)
    document = Ibex::ErrorMessages.parse(
      Ibex::ErrorMessages.render(automaton), file: "ambiguous.messages"
    )
    fixer = Ibex::Fix.new(
      SOURCE,
      file: "ambiguous.y", grammar: grammar, automaton: automaton,
      algorithm: :lalr, mode: :extended, equiv_samples: 10,
      equiv_max_tokens: 6, equiv_max_configurations: 1_000,
      messages: document, message_file: "ambiguous.messages"
    )

    impact = fixer.run.fetch(:proposals).fetch(0).dig(:side_effects, :message_catalog)

    assert_equal "evaluated", impact.fetch(:status)
    assert_equal "ambiguous.messages", impact.fetch(:file)
    assert_kind_of Array, impact.fetch(:moved)
    assert_kind_of Array, impact.fetch(:uncovered)
    assert_kind_of Array, impact.fetch(:unreachable)
  end

  private

  def proposal_descriptions(source)
    report = new_fixer(*build(source), source: source).run
    report.fetch(:proposals).map { |proposal| proposal.fetch(:description) }
  end

  def new_fixer(grammar, automaton, source: SOURCE, max_candidates: 32, verify_max_items: 1_000_000,
                conflict_index: nil)
    Ibex::Fix.new(
      source,
      file: "ambiguous.y", grammar: grammar, automaton: automaton,
      algorithm: :lalr, mode: :extended, max_candidates: max_candidates,
      equiv_samples: 10, equiv_max_tokens: 6, equiv_max_configurations: 1_000,
      verify_max_items: verify_max_items, conflict_index: conflict_index
    )
  end

  def build(source)
    ast = Ibex::Frontend::Parser.new(source, file: "ambiguous.y", mode: :extended).parse
    grammar = Ibex::Normalizer.new(ast, mode: :extended).normalize
    [grammar, Ibex::LALR::Builder.new(grammar).build]
  end
end
