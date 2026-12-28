# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../support/verifier_fault_corpus"

# Every fault names its rule, its state, and its reason. Strict verification only adds violations.
class VerifyViolationsTest < Minitest::Test
  include Ibex::TestSupport::VerifierFaultCorpus

  OPERATORS = %w['+' '-' '*' '/' ')'].freeze
  # The violations of every algorithm. A message ends before the first action that it prints.
  COMMON = {
    remove_transition: ["V1 states[0] no transition on NUMBER", "V4 states[0] NUMBER replaces an error cell with"],
    remove_action: ["V1 states[0] NUMBER selects"],
    redirect_shift: ["V1 states[0] NUMBER selects"],
    remove_goto: ["V1 states[0] nonterminal transition document has no matching goto"],
    redirect_goto: ["V1 states[0] nonterminal transition document has no matching goto"],
    add_default: ["$eof", "error", *OPERATORS].map { |name| "V4 states[0] #{name} replaces an error cell with" },
    remove_default: ["$eof", *OPERATORS].map { |name| "V1 states[1] #{name} selects" },
    remove_error_mask: ["V4 states[1] error replaces an error cell with"],
    remove_conflict: ["V8 states[10] '+' has multiple actions without a declared resolver"],
    duplicate_conflict: ["V8 states[10] '+' has more than one declared resolver"],
    redirect_conflict_shift: ["V8 states[10] '+' resolver names actions outside the cell"],
    change_conflict_choice: ["V8 states[10] '+' resolver choice does not match the ACTION cell"],
    epsilon_cycle: ["V1 states[0] nonterminal transition optional has no matching goto",
                    "V4 states[0] error replaces an error cell with",
                    "V7 states epsilon reductions can cycle without consuming $eof",
                    "V7 states epsilon reductions can cycle without consuming error"]
  }.freeze
  CORE = "[[-1, 0], [0, 0], [1, 0], [2, 0], [3, 0], [4, 0], [5, 0], [6, 0]]"
  # The reasons to refuse a state, an incomplete collection, and a state without one lookahead.
  COLLECTIONS = {
    lalr: ["item set is not a subset of an independently derived state",
           "V2 states state collection is incomplete or contains duplicate derived states",
           "V2 states[0] item set is missing 1 derived items"],
    slr: ["item core is not in the independently derived LR(0) collection",
          "V2 states SLR state collection is incomplete or contains duplicate LR(0) cores"],
    ielr: ["IELR state contains an item outside its canonical-core union",
           *["V2 states IELR partitions do not cover canonical lookaheads for core #{CORE}"] * 2]
  }.freeze

  COLLECTIONS.each_key do |algorithm|
    define_method(:"test_each_fault_of_an_#{algorithm}_automaton") do
      COMMON.each { |fault, expected| assert_equal expected, violations(algorithm, fault).first, fault }
      refused, incomplete, fewer = COLLECTIONS.fetch(algorithm)

      assert_equal [["V1 states[0] #{refused}", "V1 states[0] no item shifts document"], [incomplete]],
                   violations(algorithm, :remove_item)
      assert_equal [["V1 states[0] #{refused}", "V1 states[0] $eof selects"], [incomplete]],
                   violations(algorithm, :move_item_dot)
      assert_equal [["V1 states[15] #{refused}", "V6 states[15] state is unreachable from every entry"], []],
                   violations(algorithm, :add_unreachable_state)
      assert_equal [[], [fewer].compact], violations(algorithm, :remove_lookahead)
    end
  end

  def test_a_default_action_is_a_reduction
    document = calculator_document
    document.dig("states", 1)["default_action"] = { "type" => "error" }

    assert_equal "V4 states[1] default action must be a reduction", messages(document, false).first
  end

  def test_the_lookaheads_of_a_reduction_in_an_slr_automaton
    document = rebuilt(calculator_document, :slr)
    document.dig("states", 1, "items", 0, "lookaheads").shift

    assert_equal "V3 states[1] completed item 6 has invalid SLR lookaheads", messages(document, false).first
  end

  def test_a_conflicted_cell_selects_one_of_its_candidates
    document = calculator_document
    document.dig("states", 10, "actions")["'+'"] = { "type" => "shift", "state" => 1 }

    assert_equal ["V8 states[10] '+' selects an action outside its candidates",
                  "V8 states[10] '+' resolver choice does not match the ACTION cell"], messages(document, false)
  end

  private

  # The violations without strict verification, and those that it adds.
  def violations(algorithm, fault)
    document = rebuilt(fault == :epsilon_cycle ? epsilon_document : calculator_document, algorithm)
    inject_fault(document, fault)
    default, strict = [false, true].map { |value| messages(document, value) }
    assert_empty default - strict, [algorithm, fault].inspect
    # The comparison of contexts has its own tests.
    [default, (strict - default).grep_v(/\AV9 /)]
  end

  def rebuilt(document, algorithm)
    grammar = Ibex::IR::Validator.validate(JSON.generate(document)).grammar
    JSON.parse(Ibex::IR::Serialize.dump(Ibex::LALR::Builder.new(grammar, algorithm: algorithm).build))
  end

  def messages(document, strict)
    automaton = Ibex::IR::Validator.validate(JSON.generate(document))
    Ibex::Verify::Verifier.new(automaton, strict: strict).verify.violations.map do |violation|
      "#{violation.id} #{violation.location.delete_prefix('$.')} #{violation.message[/\A[^{]*[^{ ]/]}"
    end
  end
end
