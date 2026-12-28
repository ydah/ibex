# frozen_string_literal: true

require_relative "test_helper"

class EquivTest < Minitest::Test
  EQUIVALENT_CASES = [
    ["rule wrapper", "start: A", "start: wrapped\nwrapped: A"],
    ["alternative order", "start: A | B", "start: B | A"],
    ["recursion direction", "start: list\nlist: A | list COMMA A", "start: list\nlist: A | A COMMA list"],
    ["common prefix", "start: A B | A C", "start: A tail\ntail: B | C"],
    ["common suffix", "start: A C | B C", "start: head C\nhead: A | B"],
    ["optional wrapper", "start: %empty | A", "start: maybe\nmaybe: %empty | A"],
    ["sequence wrapper", "start: A B C", "start: A pair\npair: B C"],
    ["distributed choice", "start: A tail | B tail\ntail: C | D", "start: A C | A D | B C | B D"],
    ["alternative wrappers", "start: alpha | beta\nalpha: A\nbeta: B", "start: A | B"],
    ["epsilon concatenation", "start: A empty B\nempty: %empty", "start: A B"]
  ].freeze #: Array[[String, String, String]]

  NON_EQUIVALENT_CASES = [
    ["different terminal", "start: A", "start: B"],
    ["empty versus token", "start: %empty", "start: A"],
    ["missing suffix", "start: A B", "start: A"],
    ["missing alternative", "start: A | B", "start: A"],
    ["reversed sequence", "start: A B", "start: B A"],
    ["one versus repeated", "start: A", "start: list\nlist: A | list A"],
    ["optional versus empty", "start: %empty | A", "start: %empty"],
    ["missing factored branch", "start: A B | A C", "start: A B"],
    ["plus versus star", "start: plus\nplus: A | plus A", "start: star\nstar: %empty | star A"],
    ["different third token", "start: A B C", "start: A B D"]
  ].freeze #: Array[[String, String, String]]

  def test_ten_known_equivalent_pairs_report_no_difference
    assert_equal 10, EQUIVALENT_CASES.length
    assert_equal 10, EQUIVALENT_CASES.map { |_label, left, right| [left, right] }.uniq.length

    EQUIVALENT_CASES.each_with_index do |(label, left_rules, right_rules), index|
      left = automaton("EquivalentLeft#{index}", left_rules, extended: extended?(left_rules))
      right = automaton("EquivalentRight#{index}", right_rules, extended: extended?(right_rules))

      report = Ibex::Equiv.new(left, right, sample_count: 20, max_tokens: 6).run

      assert_equal "no_difference_within_bounds", report.fetch(:result), label
    end
  end

  def test_ten_known_non_equivalent_pairs_return_concrete_witnesses
    assert_equal 10, NON_EQUIVALENT_CASES.length
    assert_equal 10, NON_EQUIVALENT_CASES.map { |_label, left, right| [left, right] }.uniq.length

    NON_EQUIVALENT_CASES.each_with_index do |(label, left_rules, right_rules), index|
      left = automaton("DifferentLeft#{index}", left_rules, extended: extended?(left_rules))
      right = automaton("DifferentRight#{index}", right_rules, extended: extended?(right_rules))

      error = assert_raises(Ibex::Equiv::Difference, label) do
        Ibex::Equiv.new(left, right, sample_count: 20, max_tokens: 6).run
      end

      assert_kind_of Array, error.details.fetch(:witness), label
      refute_equal error.details.dig(:outcomes, :left), error.details.dig(:outcomes, :right), label
    end
  end

  def test_bounded_product_search_handles_nonidentical_equivalent_grammars
    left = automaton("Direct", "start: TOKEN")
    right = automaton("Indirect", "start: wrapper\nwrapper: TOKEN")

    report = Ibex::Equiv.new(
      left, right, sample_count: 4, max_tokens: 3, max_configurations: 100
    ).run

    assert_equal "no_difference_within_bounds", report.fetch(:result)
    assert_equal false, report.fetch(:structural_identity)
    assert_operator report.dig(:checked, :product_configurations), :>, 0
    assert_equal Ibex::Equiv::CAVEAT, report.fetch(:statement)
  end

  def test_the_product_search_finds_a_sentence_that_no_sample_has
    more = automaton("More", "start: A | A B | A C D")
    less = automaton("Less", "start: A | A B")

    { [more, less] => "left_only", [less, more] => "right_only" }.each do |pair, direction|
      reports = (0..9).map do |seed|
        assert_raises(Ibex::Equiv::Difference) { Ibex::Equiv.new(*pair, sample_count: 1, seed: seed).run }.details
      end
      assert_equal [[direction, %w[A C D]]], reports.map { |report| report.values_at(:direction, :witness) }.uniq
      assert_includes reports.map { |report| report.fetch(:method) }, "bounded_product_bfs"
    end
  end

  def test_product_budget_exhaustion_is_distinct
    left = automaton("DirectBudget", "start: TOKEN")
    right = automaton("IndirectBudget", "start: wrapper\nwrapper: TOKEN")

    error = assert_raises(Ibex::Equiv::BudgetExceeded) do
      Ibex::Equiv.new(
        left, right, sample_count: 1, max_tokens: 3, max_configurations: 1
      ).run
    end

    assert_equal "product_bfs", error.details.fetch(:phase)
  end

  def test_rejected_pairs_do_not_use_the_product_budget
    left = automaton("DirectLive", "start: A B | A C")
    right = automaton("IndirectLive", "start: A wrapper\nwrapper: B | C")

    report = Ibex::Equiv.new(left, right, sample_count: 1, max_tokens: 3, max_configurations: 4).run

    assert_equal 4, report.dig(:checked, :product_configurations)
  end

  def test_empty_sentence_is_the_shortest_witness
    left = automaton("AcceptEmpty", "start: %empty", extended: true)
    right = automaton("RejectEmpty", "start: TOKEN", extended: true)

    error = assert_raises(Ibex::Equiv::Difference) do
      Ibex::Equiv.new(left, right, sample_count: 1, max_tokens: 2).run
    end

    assert_empty error.details.fetch(:witness)
  end

  def test_rule_mapping_can_establish_structural_identity
    left = automaton("OldRule", "start: old\nold: TOKEN")
    right = automaton("NewRule", "start: new\nnew: TOKEN")

    report = Ibex::Equiv.new(left, right, rule_map: { "old" => "new" }).run

    assert_equal true, report.fetch(:structural_identity)
    assert_equal({ "old" => "new" }, report.fetch(:rule_map))
    assert_equal "no_difference_within_bounds", report.dig(:tree, :result)
  end

  def test_rule_mapping_detects_a_bounded_tree_difference
    left = automaton("OldTree", "start: old\nold: TOKEN @node OldValue(value)", extended: true)
    right = automaton("NewTree", "start: new\nnew: TOKEN @node NewValue(value)", extended: true)

    error = assert_raises(Ibex::Equiv::Difference) do
      Ibex::Equiv.new(left, right, sample_count: 1, rule_map: { "old" => "new" }).run
    end

    assert_equal "tree", error.details.fetch(:difference_kind)
    assert_equal ["TOKEN"], error.details.fetch(:witness)
  end

  def test_tables_for_one_large_grammar_are_compared_in_every_context
    words = Array.new(60) { |index| "W#{index}" }.join(" | ")
    same = grammar_tables("start: start word | word\nword: #{words}")
    merged = grammar_tables("start: A x D | B y D | A y E | B x E | word\nx: C\ny: C\nword: #{words}")

    report = Ibex::Equiv.new(*same, max_configurations: 1).run
    error = assert_raises(Ibex::Equiv::Difference) { Ibex::Equiv.new(*merged, max_configurations: 1).run }

    assert_equal %w[structural_comparison context_comparison], report.fetch(:methods)
    assert_equal "context_comparison", error.details.fetch(:method)
    assert_equal({ left: :error, right: :accepted }, error.details.fetch(:outcomes))
    assert_equal 3, error.details.fetch(:witness).length
  end

  def test_tables_that_differ_only_in_precedence_are_compared_in_every_context
    rules = "start: start '+' start | '-' start | A"
    left = automaton("Precedence", rules)
    shifts = automaton("Precedence", rules, declarations: "prechigh\nright '-' '+'\npreclow\n")
    rejects = automaton("Precedence", rules, declarations: "prechigh\nnonassoc '+'\npreclow\n")

    report = Ibex::Equiv.new(left, shifts, max_configurations: 1).run
    error = assert_raises(Ibex::Equiv::Difference) { Ibex::Equiv.new(left, rejects, max_configurations: 1).run }

    assert_equal %w[structural_comparison context_comparison], report.fetch(:methods)
    assert_equal({ left: :accepted, right: :error }, error.details.fetch(:outcomes))
  end

  def test_a_renamed_start_symbol_does_not_hide_a_difference
    rules = "%s: A x D | B y D | A y E | B x E\nx: C\ny: C"
    left = automaton("RenamedStart", format(rules, "old"))
    right = grammar_tables(format(rules, "new")).last

    error = assert_raises(Ibex::Equiv::Difference) { Ibex::Equiv.new(left, right, rule_map: { "old" => "new" }).run }

    assert_equal 3, error.details.fetch(:witness).length
  end

  def test_every_start_symbol_is_compared
    declarations = "start first second\n"
    left = automaton("Entries", "first: A\nsecond: B", extended: true, declarations: declarations)
    right = automaton("Entries", "first: A\nsecond: B B", extended: true, declarations: declarations)

    error = assert_raises(Ibex::Equiv::Difference) { Ibex::Equiv.new(left, right).run }

    assert_equal ["B"], error.details.fetch(:witness)
    assert_equal "start symbol second", error.details.fetch(:message)
  end

  def test_start_symbols_are_paired_by_name
    rules = "first: A\nsecond: B"
    left = automaton("Order", rules, extended: true, declarations: "start first second\n")
    right = automaton("Order", rules, extended: true, declarations: "start second first\n")
    single = automaton("Order", rules, extended: true, declarations: "start second\n")

    refute Ibex::Equiv.new(left, right).run.key?(:message)
    assert_match(/only one grammar has the start symbol: first/, Ibex::Equiv.new(left, single).run.fetch(:message))
  end

  def test_an_automaton_that_fails_verification_is_not_compared
    sound = automaton("Sound", "start: A B")
    states = sound.states.map do |state|
      Ibex::IR::AutomatonState.new(
        id: state.id, items: state.items, transitions: state.transitions, actions: {}, gotos: state.gotos,
        default_action: state.default_action, conflicts: state.conflicts
      )
    end
    broken = Ibex::IR::Automaton.new(
      grammar: sound.grammar, states: states, conflict_summary: sound.conflict_summary, algorithm: sound.algorithm
    )
    { left: [broken, sound], right: [sound, broken] }.each do |side, pair|
      error = assert_raises(Ibex::Error) { Ibex::Equiv.new(*pair).run }
      assert_match(/\A\(equiv\):1:1: #{side} automaton failed independent verification: A selects /, error.message)
      assert_equal "no_difference_within_bounds", Ibex::Equiv.new(*pair, verified: pair).run.fetch(:result)
    end
  end

  def test_semantic_actions_are_opaque
    left = automaton("SafeLeft", 'start: TOKEN { raise "must not run" }')
    right = automaton("SafeRight", "start: TOKEN { exit! }")

    assert_equal "no_difference_within_bounds", Ibex::Equiv.new(left, right).run.fetch(:result)
  end

  private

  def grammar_tables(rules)
    lalr = automaton("SharedGrammar", rules)
    [lalr, Ibex::LALR::Builder.new(lalr.grammar, algorithm: :ielr).build]
  end

  def extended?(rules)
    rules.include?("%empty")
  end

  def automaton(class_name, rules, extended: false, declarations: "")
    pragma = "pragma extended\n" if extended
    source = "class #{class_name}\n#{pragma}#{declarations}rule\n#{rules}\nend\n"
    ast = Ibex::Frontend::Parser.new(source, file: "#{class_name}.y", mode: :extended).parse
    grammar = Ibex::Normalizer.new(ast, mode: :extended).normalize
    Ibex::LALR::Builder.new(grammar).build
  end
end
