# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../support/verifier_fault_corpus"

class VerifyVerifierTest < Minitest::Test
  include Ibex::TestSupport::VerifierFaultCorpus

  GALLERY_ALGORITHMS = %i[slr lalr ielr lr1].freeze
  FAULTS = Ibex::TestSupport::VerifierFaultCorpus::FAULTS

  def test_all_gallery_automata_pass_default_and_strict_verification
    Dir.glob(File.expand_path("../../gallery/*/grammar.y", __dir__)).each do |path|
      grammar = normalize(File.binread(path), file: path)
      GALLERY_ALGORITHMS.each do |algorithm|
        automaton = Ibex::LALR::Builder.new(grammar, algorithm: algorithm).build

        [false, true].each do |strict|
          result = Ibex::Verify::Verifier.new(automaton, strict: strict).verify
          assert result.valid?,
                 "#{path} #{algorithm} strict=#{strict}: #{result.violations.map(&:to_h).inspect}"
        end
      end
    end
  end

  def test_declared_error_reductions_pass_and_other_reductions_in_error_cells_do_not
    source = <<~GRAMMAR
      class P
      pragma extended
      prechigh
        nonassoc '<'
      preclow
      %on_error_reduce item
      %on_error_reduce expr
      rule
      start: expr ';' | item BAD
      expr: expr '<' expr | item | '(' expr ')'
      item: NUM
      end
    GRAMMAR
    grammar = normalize(source, file: "on_error.y")
    undeclared = normalize(source.gsub(/^%on_error_reduce.*\n/, ""), file: "on_error.y")
    GALLERY_ALGORITHMS.each do |algorithm|
      automaton = Ibex::LALR::Builder.new(grammar, algorithm: algorithm).build
      [false, true].each do |strict|
        result = Ibex::Verify::Verifier.new(automaton, strict: strict).verify
        assert result.valid?, "#{algorithm} strict=#{strict}: #{result.violations.map(&:to_h).inspect}"
      end

      altered = Ibex::IR::Automaton.new(
        grammar: undeclared, states: automaton.states, conflict_summary: automaton.conflict_summary,
        algorithm: automaton.algorithm, entry_states: automaton.entry_states,
        entry_construction: automaton.entry_construction
      )
      assert_equal ["V4"], Ibex::Verify::Verifier.new(altered).verify.violations.map(&:id).uniq
    end
  end

  def test_strict_lr1_accepts_a_state_whose_items_are_a_subset_of_another_state
    grammar = normalize("class P\nrule\nstart: expr ';' | item BAD\nexpr: expr '<' expr | item | '(' expr ')'\n" \
                        "item: NUM\nend\n", file: "subset.y")
    automaton = Ibex::LALR::Builder.new(grammar, algorithm: :lr1).build

    result = Ibex::Verify::Verifier.new(automaton, strict: true).verify

    assert result.valid?, result.violations.map(&:to_h).inspect
  end

  def test_twenty_structurally_valid_fault_types_are_all_detected
    assert_equal 20, FAULTS.length

    FAULTS.each do |fault|
      document = fault == :epsilon_cycle ? epsilon_document : calculator_document
      inject_fault(document, fault)
      automaton = Ibex::IR::Validator.validate(JSON.generate(document))
      assert_instance_of Ibex::IR::Automaton, automaton, fault

      result = Ibex::Verify::Verifier.new(automaton, strict: true).verify
      refute result.valid?, "#{fault} escaped verification"
    end
  end

  def test_a_symbol_without_a_transition_and_a_transition_to_another_state_are_detected
    source = "class P\nrule\ns: A a D | B b D | A b E | B a E | F s\na: C\nb: C\nend\n"
    grammar = normalize(source, file: "sentences.y")
    %i[slr lalr ielr lr1].each do |algorithm|
      document = JSON.parse(Ibex::IR::Serialize.dump(Ibex::LALR::Builder.new(grammar, algorithm: algorithm).build))
      states = document.fetch("states")
      states.each_with_index do |state, index|
        state.fetch("transitions").each do |symbol, target|
          [nil, *states.each_index.to_a - [target]].each do |other|
            assert_transition_fault(document, index, symbol, other)
          end
        end
      end
    end
  end

  def test_epsilon_cycle_is_reported_as_a_termination_violation
    document = epsilon_document
    inject_fault(document, :epsilon_cycle)
    automaton = Ibex::IR::Validator.validate(JSON.generate(document))

    result = Ibex::Verify::Verifier.new(automaton).verify

    assert_includes result.violations.map(&:id), "V7"
  end

  def test_unreachable_state_is_reported
    document = calculator_document
    inject_fault(document, :add_unreachable_state)
    automaton = Ibex::IR::Validator.validate(JSON.generate(document))

    result = Ibex::Verify::Verifier.new(automaton).verify

    assert_includes result.violations.map(&:id), "V6"
  end

  def test_reference_implementation_does_not_reference_the_builder
    root = File.expand_path("../../lib/ibex/verify", __dir__)
    source = Dir.glob("#{root}/**/*.rb").map { |path| File.binread(path) }.join

    refute_includes source, "LALR::Builder"
    refute_includes source, "lalr/builder"
  end

  def test_multiple_entries_and_isolated_entries_preserve_augmented_item_identity
    grammar = normalize(<<~GRAMMAR, file: "entries.y")
      class EntriesParser
      pragma extended
      start program expression
      rule
      program: A B
      expression: A
      end
    GRAMMAR

    GALLERY_ALGORITHMS.product([false, true]).each do |algorithm, entry_isolation|
      automaton = Ibex::LALR::Builder.new(
        grammar, algorithm: algorithm, entry_isolation: entry_isolation
      ).build
      result = Ibex::Verify::Verifier.new(automaton, strict: true).verify

      assert result.valid?,
             "#{algorithm} entry_isolation=#{entry_isolation}: #{result.violations.map(&:to_h).inspect}"
    end
  end

  def test_an_entry_can_use_the_start_symbol_of_another_entry
    grammar = normalize(<<~GRAMMAR, file: "nested_entries.y")
      class NestedEntriesParser
      pragma extended
      start program block statement
      rule
      program: block | program block
      block: statement
      statement: A | "{" program "}"
      end
    GRAMMAR

    GALLERY_ALGORITHMS.product([false, true]).each do |algorithm, entry_isolation|
      automaton = Ibex::LALR::Builder.new(
        grammar, algorithm: algorithm, entry_isolation: entry_isolation
      ).build
      result = Ibex::Verify::Verifier.new(automaton, strict: true).verify

      assert_empty result.violations.map(&:to_h), "#{algorithm} entry_isolation=#{entry_isolation}"
    end
  end

  def test_rules_without_a_sentence_are_reported_only_as_unproductive
    grammar = normalize("class P\nrule\nstart: a a '+'\na: start Z '+'\nend\n", file: "unproductive.y")

    GALLERY_ALGORITHMS.each do |algorithm|
      automaton = Ibex::LALR::Builder.new(grammar, algorithm: algorithm).build
      result = Ibex::Verify::Verifier.new(automaton, strict: true).verify

      assert_equal ["V6"], result.violations.map(&:id).uniq, algorithm
    end
  end

  def test_lalr_and_ielr_references_do_not_enumerate_canonical_states
    grammar = normalize(File.binread(File.join(__dir__, "../../lib/ibex/frontend/grammar.y")), file: "grammar.y")
    lalr = Ibex::LALR::Builder.new(grammar).build
    ielr = Ibex::LALR::Builder.new(grammar, algorithm: :ielr).build

    [lalr, ielr].each do |automaton|
      result = Ibex::Verify::Verifier.new(automaton, max_states: lalr.states.length).verify

      assert_empty result.violations.map(&:to_h), automaton.algorithm
    end
  end

  def test_reference_collection_has_explicit_state_and_item_budgets
    automaton = build_calculator

    assert_raises(Ibex::Verify::BudgetExceeded) do
      Ibex::Verify::Verifier.new(automaton, max_states: 1).verify
    end
    assert_raises(Ibex::Verify::BudgetExceeded) do
      Ibex::Verify::Verifier.new(automaton, max_items: 1).verify
    end
  end

  # Changes the transition and the action or goto that repeats it, so that the two still agree.
  def assert_transition_fault(document, index, symbol, target)
    copy = JSON.parse(JSON.generate(document))
    state = copy.fetch("states").fetch(index)
    if target
      state["transitions"][symbol] = target
      state["gotos"].key?(symbol) ? state["gotos"][symbol] = target : state["actions"][symbol]["state"] = target
    else
      %w[transitions gotos actions].each { |name| state[name].delete(symbol) }
    end
    result = Ibex::Verify::Verifier.new(Ibex::IR::Validator.validate(JSON.generate(copy))).verify

    refute_predicate result, :valid?, "#{document['algorithm']} state #{index}: #{symbol} to #{target.inspect}"
  end
end
