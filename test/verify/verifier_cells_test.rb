# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../support/verifier_fault_corpus"

# The verifier must look at cells that only the table or only the items name.
class VerifierCellsTest < Minitest::Test
  include Ibex::TestSupport::VerifierFaultCorpus

  def test_epsilon_cycles_are_found_in_named_cells_and_in_the_default_action
    %w[actions default_action].each do |place|
      document = epsilon_document
      inject_fault(document, :epsilon_cycle)
      state = document.fetch("states").first
      reduction = state.fetch("default_action")
      state["actions"].delete_if { |_, action| action.fetch("type") == "reduce" }
      if place == "actions"
        state["actions"]["$eof"] = reduction
        state["default_action"] = nil
      end

      assert_includes violation_ids(document), "V7", place
    end
  end

  def test_an_action_in_any_error_cell_is_reported
    document = calculator_document
    terminals = document.dig("grammar", "symbols").select { |symbol| symbol.fetch("kind") == "terminal" }
    index = document.fetch("states").index { |state| state["default_action"].nil? && state["actions"].any? }
    empty = terminals.map { |symbol| symbol.fetch("name") } - document.dig("states", index, "actions").keys

    refute_empty empty
    empty.each do |symbol|
      copy = JSON.parse(JSON.generate(document))
      copy["states"][index]["actions"][symbol] = { "type" => "reduce", "production" => 0 }

      assert_includes violation_ids(copy), "V4", symbol
    end
  end

  private

  def violation_ids(document)
    automaton = Ibex::IR::Validator.validate(JSON.generate(document))
    Ibex::Verify::Verifier.new(automaton).verify.violations.map(&:id)
  end
end
