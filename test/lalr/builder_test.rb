# frozen_string_literal: true

require_relative "../test_helper"

# rubocop:disable Metrics/ClassLength -- the cases exercise one public builder contract across all strategies.
class LALRBuilderTest < Minitest::Test
  def build(source, algorithm: :lalr, lalr_strategy: :direct)
    ast = Ibex::Frontend::Parser.new(source, file: "builder.y").parse
    grammar = Ibex::Normalizer.new(ast).normalize
    Ibex::LALR::Builder.new(grammar, algorithm: algorithm, lalr_strategy: lalr_strategy).build
  end

  def test_builds_textbook_lalr_collection_deterministically
    source = <<~GRAMMAR
      class P
      rule
      start: pair pair
      pair: 'c' pair | 'd'
      end
    GRAMMAR
    first = build(source)
    second = build(source)
    assert_equal 7, first.states.length
    assert_equal Ibex::IR::Serialize.dump(first), Ibex::IR::Serialize.dump(second)
    assert_equal 0, first.conflict_summary[:sr]
    assert(first.states.any? { |state| state.actions.values.any? { |action| action[:type] == :accept } })
  end

  def test_exposes_immutable_structural_build_metrics
    ast = Ibex::Frontend::Parser.new(<<~GRAMMAR, file: "metrics.y").parse
      class P
      rule
      start: pair pair
      pair: 'c' pair | 'd'
      end
    GRAMMAR
    grammar = Ibex::Normalizer.new(ast).normalize
    builder = Ibex::LALR::Builder.new(grammar)

    assert_nil builder.metrics
    automaton = builder.build
    metrics = builder.metrics

    assert_equal 7, metrics.construction_states
    assert_nil metrics.canonical_states
    assert_equal automaton.states.length, metrics.final_states
    assert_equal :direct_lalr, metrics.strategy
    assert_predicate metrics, :frozen?
    assert_raises(FrozenError) { metrics.instance_variable_set(:@final_states, 0) }
  end

  def test_direct_lalr_is_byte_identical_to_canonical_merge
    source = <<~GRAMMAR
      class P
      token IF THEN ELSE ID
      expect 1
      rule
      start: statements
      statements: statements statement | statement
      statement: IF value THEN statement
               | IF value THEN statement ELSE statement
               | ID
      value: ID
      end
    GRAMMAR

    direct = build(source)
    reference = build(source, lalr_strategy: :canonical_merge)

    assert_equal Ibex::IR::Serialize.dump(reference), Ibex::IR::Serialize.dump(direct)
  end

  def test_canonical_merge_remains_an_explicit_reference_strategy
    ast = Ibex::Frontend::Parser.new(<<~GRAMMAR, file: "reference.y").parse
      class P
      rule
      start: pair pair
      pair: 'c' pair | 'd'
      end
    GRAMMAR
    grammar = Ibex::Normalizer.new(ast).normalize
    builder = Ibex::LALR::Builder.new(grammar, lalr_strategy: :canonical_merge)

    builder.build
    metrics = builder.metrics
    assert_equal 10, metrics.construction_states
    assert_equal 10, metrics.canonical_states
    assert_equal :canonical_merge, metrics.strategy
  end

  def test_rejects_unknown_settings
    grammar = build(<<~GRAMMAR).grammar
      class P
      rule
      start:
      end
    GRAMMAR

    { { algorithm: :mystery } => "unknown parser algorithm :mystery",
      { lalr_strategy: :mystery } => "unknown LALR construction strategy :mystery",
      { ielr_strategy: :mystery } => "unknown IELR construction strategy :mystery",
      { starts: [] } => "starts must be a nonempty subset of grammar starts",
      { starts: %w[start other] } => "starts must be a nonempty subset of grammar starts" }.each do |options, message|
      error = assert_raises(ArgumentError) { Ibex::LALR::Builder.new(grammar, **options) }
      assert_equal message, error.message
    end
  end

  def test_dangling_else_records_default_shift_and_expectation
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
    expected = { sr: 1, resolved_sr: 0, rr: 0, expected_sr: 1, expectation_met: true }
    assert_equal expected, automaton.conflict_summary
    conflict = automaton.states.flat_map(&:conflicts).find { |item| item[:type] == :shift_reduce }
    assert_equal "ELSE", conflict[:symbol]
    assert_equal({ by: :default_shift, chose: :shift }, conflict[:resolution])
  end

  def test_precedence_associativity_and_nonassoc_resolve_conflicts
    automaton = build(<<~GRAMMAR)
      class P
      token NUM
      preclow
      nonassoc '<'
      left '+'
      left '*'
      right '^'
      right UMINUS
      prechigh
      rule
      expr: expr '+' expr
          | expr '*' expr
          | expr '^' expr
          | expr '<' expr
          | '-' expr = UMINUS
          | NUM
      end
    GRAMMAR
    conflicts = automaton.states.flat_map(&:conflicts).select { |item| item[:type] == :shift_reduce }
    assert(conflicts.any? { |item| item[:resolution][:chose] == :reduce })
    assert(conflicts.any? { |item| item[:resolution][:chose] == :shift })
    assert(conflicts.any? { |item| item[:resolution][:chose] == :error })
    assert(automaton.states.any? { |state| state.actions.values.any? { |action| action[:type] == :error } })
  end

  def test_reduce_reduce_uses_definition_order
    automaton = build(<<~GRAMMAR)
      class P
      rule
      start: first | second
      first: TOKEN
      second: TOKEN
      end
    GRAMMAR
    conflict = automaton.states.flat_map(&:conflicts).find { |item| item[:type] == :reduce_reduce }
    assert_equal [2, 3], conflict[:reductions]
    assert_equal 2, conflict[:resolution][:chose]
    assert_equal 1, automaton.conflict_summary[:rr]
  end

  def test_expect_rr_matches_reduce_reduce_conflicts
    source = <<~GRAMMAR
      class P
      pragma extended
      %expect-rr 1
      rule
      start: first | second
      first: TOKEN
      second: TOKEN
      end
    GRAMMAR
    ast = Ibex::Frontend::Parser.new(source, file: "builder.y").parse
    grammar = Ibex::Normalizer.new(ast, mode: :extended).normalize
    summary = Ibex::LALR::Builder.new(grammar).build.conflict_summary

    assert_equal 1, summary[:expected_rr]
    assert summary[:rr_expectation_met]
  end

  def test_conflicts_caused_by_midrule_actions_retain_source_attribution
    automaton = build(<<~GRAMMAR)
      class P
      pragma extended
      rule
      start: A { result = val[0] } B | A B
      end
    GRAMMAR

    conflict = automaton.states.flat_map(&:conflicts).fetch(0)
    assert_equal :shift_reduce, conflict[:type]
    assert_equal "B", conflict[:symbol]
    assert_equal [{ file: "builder.y", line: 4, column: 10 }], conflict[:midrule_origins]
    serialized = Ibex::IR::Serialize.dump(automaton)
    assert_equal serialized, Ibex::IR::Serialize.dump(Ibex::IR::Validator.validate(serialized))
  end

  def test_automaton_round_trip_and_report
    automaton = build(<<~GRAMMAR)
      class P
      token A B C BAD
      rule
      start: list
      list: list item | item
      item: A | B | C
      end
    GRAMMAR
    assert(automaton.states.any?(&:default_action))
    dumped = Ibex::IR::Serialize.dump(automaton)
    assert_equal dumped, Ibex::IR::Serialize.dump(Ibex::IR::Serialize.load(dumped))
    report = Ibex::Codegen::Report.render(automaton)
    assert_includes report, "State 0"
    assert_includes report, "$accept ->"
    assert_includes report, "default: reduce"
    assert_includes report, "Conflicts: 0 shift/reduce"
  end

  def test_building_from_the_current_grammar_emits_the_current_automaton
    path = File.expand_path("../fixtures/ir/grammar.json", __dir__)
    grammar = Ibex::IR::Validator.validate(File.read(path))

    automaton = Ibex::LALR::Builder.new(grammar, algorithm: :ielr).build

    assert_equal Ibex::IR::SCHEMA_VERSION, automaton.schema_version
    assert_equal Ibex::IR::SCHEMA_VERSION, automaton.grammar.schema_version
    Ibex::IR::Validator.validate(Ibex::IR::Serialize.dump(automaton))
  end

  def test_lr1_avoids_lalr_core_merge_conflicts
    source = <<~GRAMMAR
      class P
      rule
      start: 'a' first 'd'
           | 'b' first 'e'
           | 'a' second 'e'
           | 'b' second 'd'
      first: 'c'
      second: 'c'
      end
    GRAMMAR
    lalr = build(source, algorithm: :lalr)
    ielr = build(source, algorithm: :ielr)
    lr1 = build(source, algorithm: :lr1)
    assert_ielr_conflict_behavior(lalr, ielr, lr1)
    validated = Ibex::IR::Validator.validate(Ibex::IR::Serialize.dump(ielr))
    assert_equal Ibex::IR::Serialize.dump(ielr), Ibex::IR::Serialize.dump(validated)
    assert_equal "lr1", lr1.algorithm
  end

  def test_ielr_merges_compatible_states_while_splitting_an_inadequate_core
    source = <<~GRAMMAR
      class P
      rule
      start: problem | 'x' pair pair
      problem: 'a' first 'd'
             | 'b' first 'e'
             | 'a' second 'e'
             | 'b' second 'd'
      first: 'c'
      second: 'c'
      pair: 'm' pair | 'n'
      end
    GRAMMAR

    lalr = build(source, algorithm: :lalr)
    ielr = build(source, algorithm: :ielr)
    lr1 = build(source, algorithm: :lr1)

    assert_ielr_conflict_behavior(lalr, ielr, lr1)
    assert_operator ielr.states.length, :>, lalr.states.length
    assert_operator ielr.states.length, :<, lr1.states.length
    assert_simulation_equivalence(ielr, lr1)
  end

  def assert_simulation_equivalence(ielr, lr1)
    terminals = ["'a'", "'b'", "'c'", "'d'", "'e'"]
    sentences = (0..4).flat_map { |length| terminals.repeated_permutation(length).to_a }
    ielr_simulator = Ibex::TableSimulation::Simulator.new(ielr)
    lr1_simulator = Ibex::TableSimulation::Simulator.new(lr1)
    sentences.each do |sentence|
      assert_equal lr1_simulator.simulate(sentence).status, ielr_simulator.simulate(sentence).status, sentence.inspect
    end
  end

  def assert_ielr_conflict_behavior(lalr, ielr, lr1)
    assert_operator lalr.conflict_summary[:rr], :>, 0
    assert_equal 0, ielr.conflict_summary[:rr]
    assert_equal 0, lr1.conflict_summary[:rr]
    assert_equal lr1.conflict_summary, ielr.conflict_summary
    assert_operator ielr.states.length, :>=, lalr.states.length
    assert_operator ielr.states.length, :<=, lr1.states.length
    assert_equal "ielr1", ielr.algorithm
  end

  def test_lalr_avoids_slr_follow_set_conflict
    source = <<~GRAMMAR
      class P
      rule
      start: left '=' right | right
      left: '*' right | ID
      right: left
      end
    GRAMMAR
    slr = build(source, algorithm: :slr)
    lalr = build(source, algorithm: :lalr)
    assert_operator slr.conflict_summary[:sr], :>, 0
    assert_equal 0, lalr.conflict_summary[:sr]
    assert_equal "slr", slr.algorithm
  end
end
# rubocop:enable Metrics/ClassLength
