# frozen_string_literal: true

require_relative "../test_helper"

class ContextComparisonTest < Minitest::Test
  LALR_MERGE = "s: A x D | B y D | A y E | B x E\nx: C\ny: C"
  WORDS = Array.new(40) { |index| "W#{index}" }.freeze

  def test_strict_ielr_verification_does_not_depend_on_the_number_of_terminals
    result = verify(build("#{LALR_MERGE}\ns: word\nword: #{WORDS.join(' | ')}", :ielr))

    assert_predicate result, :valid?, result.violations.map(&:message).inspect
  end

  def test_an_lalr_table_does_not_pass_as_ielr
    lalr = build(LALR_MERGE, :lalr)
    result = verify(copy(lalr, algorithm: "ielr1"))

    assert_equal ["V9"], result.violations.map(&:id)
    assert_match(/[DE] selects reduce \d after "s" [AB] C, but canonical LR\(1\) selects reduce \d/,
                 result.violations.fetch(0).message)
  end

  def test_agreement_in_all_contexts_excludes_language_differences
    random = Random.new(3)
    outcomes = Array.new(120) do
      grammar = grammar(random_rules(random))
      tables = %i[slr lalr ielr lr1].to_h { |name| [name, build_table(grammar, name)] }
      refute differs?(grammar, tables.fetch(:ielr))
      refute differs?(grammar, tables.fetch(:lr1))
      tables.values_at(:slr, :lalr).map do |table|
        same_language = Ibex::Verify::LanguageWitness.new(grammar, table, max_tokens: 5, max_cases: 500)
                                                     .verify.differences.empty?
        differs = differs?(grammar, table)
        assert same_language || differs
        differs
      end
    end

    assert_equal [false, true], outcomes.flatten.uniq.sort_by(&:to_s)
  end

  def test_a_transition_that_no_item_shifts_is_reported
    %i[slr lalr ielr lr1].each do |algorithm|
      table = build("s: A B | C", algorithm)
      b, c = %w[B C].map { |name| table.grammar.symbol(name).id }
      target = table.states.fetch(0).transitions.fetch(c)
      states = table.states.map do |state|
        next state unless state.transitions.key?(b)

        Ibex::IR::AutomatonState.new(
          id: state.id, items: state.items, transitions: state.transitions.merge(c => target),
          actions: state.actions.merge(c => { type: :shift, state: target }), gotos: state.gotos,
          default_action: state.default_action, conflicts: state.conflicts
        )
      end

      result = Ibex::Verify::Verifier.new(copy(table, states: states)).verify
      assert_includes result.violations.map(&:message), "no item shifts C", algorithm
    end
  end

  def test_a_cell_can_resolve_reductions_before_a_shift
    table = build("s: a | b | A B\na: c B\nb: d B\nc: A\nd: A", :lalr)
    state = table.states.find { |candidate| candidate.conflicts.length == 2 }
    reductions, shift = state.conflicts
    other = reductions.fetch(:reductions).last
    changed = reductions.merge(resolution: reductions.fetch(:resolution).merge(chose: other))

    assert_predicate verify(table), :valid?
    [[shift], [reductions], [reductions, reductions, shift], [changed, shift]].each do |conflicts|
      altered = Ibex::IR::AutomatonState.new(
        id: state.id, items: state.items, transitions: state.transitions, actions: state.actions, gotos: state.gotos,
        default_action: state.default_action, conflicts: conflicts
      )
      states = table.states.map { |candidate| candidate.equal?(state) ? altered : candidate }

      assert_includes verify(copy(table, states: states)).violations.map(&:id), "V8"
    end
  end

  def test_canonical_tables_are_compared_for_all_terminals_at_once
    grammar = grammar(LALR_MERGE)
    lalr, ielr, lr1 = %i[lalr ielr lr1].map { |algorithm| build_table(grammar, algorithm) }

    assert_empty Ibex::Verify::ContextComparison.new(grammar, [ielr, lr1]).differences
    assert_equal(
      Ibex::Verify::ContextComparison.new(grammar, [lalr, ielr]).differences.map(&:terminal).sort,
      Ibex::Verify::ContextComparison.new(grammar, [lalr, lr1]).differences.map(&:terminal).sort
    )
  end

  def test_context_budget_is_explicit
    table = build(LALR_MERGE, :lalr)

    assert_raises(Ibex::Verify::BudgetExceeded) do
      Ibex::Verify::ContextComparison.new(table.grammar, [table], max_contexts: 2).difference
    end
  end

  private

  def verify(automaton) = Ibex::Verify::Verifier.new(automaton, strict: true).verify

  def differs?(grammar, table) = !Ibex::Verify::ContextComparison.new(grammar, [table]).difference.nil?

  def build(rules, algorithm) = build_table(grammar(rules), algorithm)

  def build_table(grammar, algorithm) = Ibex::LALR::Builder.new(grammar, algorithm: algorithm).build

  def grammar(rules)
    source = "class P\nrule\n#{rules}\nend\n"
    Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "contexts.y").parse).normalize
  end

  def copy(automaton, states: automaton.states, algorithm: automaton.algorithm)
    Ibex::IR::Automaton.new(
      grammar: automaton.grammar, states: states, conflict_summary: automaton.conflict_summary, algorithm: algorithm,
      entry_states: automaton.entry_states, entry_construction: automaton.entry_construction
    )
  end

  # A terminal in every rule keeps each nonterminal productive.
  def random_rules(random)
    %w[s p q].map do |name|
      alternatives = Array.new(random.rand(1..3)) do
        Array.new(random.rand(0..4)) { (random.rand < 0.45 ? %w[s p q] : %w[A B C]).sample(random: random) }
      end
      "#{name}: #{[%w[A], *alternatives].uniq.map { |rhs| rhs.join(' ') }.join(' | ')}"
    end.join("\n")
  end
end
