# frozen_string_literal: true

require_relative "../test_helper"

class CounterexampleTest < Minitest::Test
  def build(source)
    ast = Ibex::Frontend::Parser.new(source, file: "counterexample.y").parse
    Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
  end

  def test_shift_reduce_witness_reaches_conflict_with_both_interpretations
    automaton = build(<<~GRAMMAR)
      class P
      token IF THEN ELSE ID
      expect 1
      rule
      stmt: IF expr THEN stmt
          | IF expr THEN stmt ELSE stmt
          | ID
      expr: ID
      end
    GRAMMAR
    example = Ibex::LALR::Counterexample.new(automaton).all.first
    assert_equal :shift_reduce, example[:type]
    assert example[:unifying]
    assert_equal %w[IF ID THEN IF ID THEN ID ELSE ID], example[:sentence]
    assert_equal "ELSE", example[:sentence][example[:lookahead_index]]
    kinds = example[:interpretations].map { |item| item[:kind] }
    assert_equal %i[shift reduce], kinds
    trees = example[:interpretations].map { |item| item[:tree] }
    tree_symbols = trees.map { |tree| tree[:symbol] }
    assert_equal %w[stmt stmt], tree_symbols
    refute_equal trees.first, trees.last
  end

  def test_reduce_reduce_witness_has_two_derivation_trees
    automaton = build(<<~GRAMMAR)
      class P
      rule
      start: first | second
      first: TOKEN
      second: TOKEN
      end
    GRAMMAR
    example = Ibex::LALR::Counterexample.new(automaton).all.first
    assert_equal :reduce_reduce, example[:type]
    assert example[:unifying]
    assert_equal({ status: :found, exhausted: false }, example.fetch(:search).slice(:status, :exhausted))
    assert_equal ["TOKEN"], example[:sentence]
    assert_equal 2, example[:interpretations].length
    productions = example[:interpretations].map { |item| item[:production] }
    assert_equal [2, 3], productions
  end

  def test_falls_back_for_a_nonunifying_lalr_conflict
    automaton = build(<<~GRAMMAR)
      class P
      rule
      start: first 'a' 'd'
           | second 'b' 'd'
           | first 'b' 'e'
           | second 'a' 'e'
      first: 'c'
      second: 'c'
      end
    GRAMMAR
    examples = Ibex::LALR::Counterexample.new(automaton).all
    assert examples.any?
    refute examples.first[:unifying]
    refute examples.first[:inconclusive]
    assert_equal :not_found, examples.first.dig(:search, :status)
  end

  def test_nonunifying_path_is_one_on_which_the_conflict_occurs
    automaton = build("class Merged\nrule\ns: P a X | P b Y | Q R a Z W | Q R b Z V\na: T\nb: T\nend\n")
    example = Ibex::LALR::Counterexample.new(automaton).all.fetch(0)

    refute example[:unifying]
    assert_equal %w[Q R T Z], example[:sentence]
  end

  def test_report_includes_unifying_counterexample_and_derivations
    automaton = build("class P\nexpect 1\nrule\nstart: start start | TOKEN\nend\n")
    report = Ibex::Codegen::Report.render(automaton)
    assert_includes report, "unifying counterexample:"
    assert_includes report, "shift derivation:"
    assert_includes report, "reduce derivation:"
  end

  def test_search_budgets_are_forwarded_to_conflict_search
    automaton = build("class P\nexpect 1\nrule\nstart: start start | TOKEN\nend\n")
    captured = nil
    search = Object.new
    outcome = { status: :not_found, result: nil, explored: 0, exhausted: false,
                bounds: { max_tokens: 7, max_configurations: 123 } }
    search.define_singleton_method(:call) { outcome }

    factory = lambda do |*_arguments, **options|
      captured = options
      search
    end
    Ibex::LALR::ConflictSearch.stub(:new, factory) do
      Ibex::LALR::Counterexample.new(automaton, max_tokens: 7, max_configurations: 123).all
    end

    assert_equal({ max_tokens: 7, max_configurations: 123 }, captured.except(:prefix_spaces))
  end

  def test_search_budget_defaults_remain_stable
    assert_equal 32, Ibex::LALR::Counterexample::DEFAULT_MAX_TOKENS
    assert_equal 50_000, Ibex::LALR::Counterexample::DEFAULT_MAX_CONFIGURATIONS
  end

  def test_configuration_preserves_struct_api
    states = [0, 1]
    nodes = [{ symbol: "TOKEN" }]
    configuration = Ibex::LALR::ConflictSearch::Configuration.new(states: states, nodes: nodes)

    assert_kind_of Struct, configuration
    assert_equal configuration, configuration.dup
    assert_equal configuration.hash, configuration.dup.hash
    assert_equal %i[states nodes], configuration.members
    assert_equal states, configuration[0]
    assert_equal nodes, configuration[:nodes]
    assert_equal [states, nodes], configuration.deconstruct
    configuration.states = [2]
    configuration.nodes = []
    assert_equal [[2], []], configuration.values
    assert_raises(ArgumentError) { Ibex::LALR::ConflictSearch::Configuration.new(states, nodes) }
  end

  def test_unknown_conflict_symbol_falls_back_without_initialization_error
    automaton = build("class P\nrule\nstart: TOKEN\nend\n")
    conflict = { type: :shift_reduce, symbol: "UNKNOWN", shift_to: 0, reduce: 0,
                 resolution: { by: :default_shift, chose: :shift } }
    state = automaton.states.first
    state_with_conflict = Ibex::IR::AutomatonState.new(
      id: state.id, items: state.items, transitions: state.transitions, actions: state.actions,
      gotos: state.gotos, default_action: state.default_action, conflicts: [conflict]
    )
    states = automaton.states.dup
    states[state.id] = state_with_conflict
    automaton_with_conflict = Ibex::IR::Automaton.new(
      grammar: automaton.grammar, states: states, conflict_summary: automaton.conflict_summary,
      algorithm: automaton.algorithm, grammar_digest: automaton.grammar_digest
    )

    search = Ibex::LALR::ConflictSearch.new(automaton_with_conflict, state_with_conflict, conflict)
    outcome = search.call
    assert_equal :not_found, outcome.fetch(:status)
    refute outcome.fetch(:exhausted)
    example = Ibex::LALR::Counterexample.new(automaton_with_conflict).all.first
    refute example[:unifying]
    refute example[:inconclusive]
    assert_equal :shift_reduce, example[:type]
  end

  def test_configuration_exhaustion_is_an_explicit_inconclusive_outcome
    automaton = build("class P\nexpect 1\nrule\nstart: start start | TOKEN\nend\n")
    example = Ibex::LALR::Counterexample.new(automaton, max_tokens: 16, max_configurations: 1).all.first

    refute example.fetch(:unifying)
    assert example.fetch(:inconclusive)
    assert_equal :exhausted, example.dig(:search, :status)
    assert example.dig(:search, :exhausted)
    assert_equal 1, example.dig(:search, :explored)
    assert_equal({ max_tokens: 16, max_configurations: 1 }, example.dig(:search, :bounds))
  end

  def test_token_budget_includes_a_non_eof_conflict_lookahead
    automaton = build("class P\nexpect 1\nrule\nstart: start start | TOKEN\nend\n")

    refute Ibex::LALR::Counterexample.new(automaton, max_tokens: 2).all.first[:unifying]
    boundary = Ibex::LALR::Counterexample.new(automaton, max_tokens: 3).all.first
    assert boundary[:unifying]
    assert_equal 3, boundary[:sentence].length
  end

  def test_eof_conflict_lookahead_does_not_consume_the_token_budget
    automaton = build(<<~GRAMMAR)
      class P
      rule
      start: first | second
      first: TOKEN
      second: TOKEN
      end
    GRAMMAR

    boundary = Ibex::LALR::Counterexample.new(automaton, max_tokens: 1).all.first
    assert boundary[:unifying]
    assert_equal ["TOKEN"], boundary[:sentence]
  end

  def test_public_search_budgets_require_positive_integers
    automaton = build("class P\nrule\nstart: TOKEN\nend\n")
    invalid_limits = { max_tokens: [0, "1"], max_configurations: [-1, 1.5] }

    invalid_limits.each do |name, values|
      values.each do |value|
        options = { name => value }
        error = assert_raises(ArgumentError) { Ibex::LALR::Counterexample.new(automaton, **options) }
        assert_equal "#{name} must be a positive Integer", error.message

        error = assert_raises(ArgumentError) { Ibex::Codegen::Report.render(automaton, **options) }
        assert_equal "#{name} must be a positive Integer", error.message
      end
    end
  end

  def test_report_search_budgets_can_force_a_nonunifying_fallback
    automaton = build(<<~GRAMMAR)
      class P
      token IF THEN ELSE ID
      expect 1
      rule
      stmt: IF expr THEN stmt
          | IF expr THEN stmt ELSE stmt
          | ID
      expr: ID
      end
    GRAMMAR

    token_limited = Ibex::Codegen::Report.render(automaton, max_tokens: 8)
    configuration_limited = Ibex::Codegen::Report.render(automaton, max_configurations: 100)
    assert_includes token_limited, "nonunifying witness:"
    assert_includes configuration_limited, "inconclusive reachability witness:"
    assert_includes configuration_limited, "search exhausted after 100 configurations; no classification was made"
  end
end
