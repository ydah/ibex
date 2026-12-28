# frozen_string_literal: true

require_relative "test_helper"

class ErrorMessagesUpdateTest < Minitest::Test
  ENTRIES = [["Z", "E0009", 1], ["Y", "E0003", 1], ["A A", "E0012", 1], ["B", "E0010", 0]].freeze

  def test_the_entries_are_ordered_and_keep_their_identifiers
    update = Ibex::ErrorMessages.update(automaton, existing: parse(source))

    assert_equal [["E0010", :active, 0], ["E0013", :active, 1], ["E0012", :active, 2], ["E0014", :active, 3],
                  ["E0003", :unreachable, 1], ["E0009", :unreachable, 1]], rows(parse(update.source))
    assert_equal ["E0009: Z", "E0003: Y"], update.unreachable
    assert_equal ["E0012: state 1 -> 2"], update.moved
    assert_empty update.unresolved
  end

  def test_a_repeated_update_changes_nothing
    first = Ibex::ErrorMessages.update(automaton, existing: parse(source))
    second = Ibex::ErrorMessages.update(automaton, existing: parse(first.source))

    assert_equal first.source, second.source
    assert_empty [*second.uncovered, *second.moved]
  end

  def test_a_new_document_numbers_the_states_from_one
    update = Ibex::ErrorMessages.update(automaton)

    assert_equal [["E0001", :active, 0], ["E0002", :active, 1], ["E0003", :active, 2], ["E0004", :active, 3]],
                 rows(parse(update.source))
    assert_equal 4, update.uncovered.length
  end

  private

  def automaton
    ast = Ibex::Frontend::Parser.new("class P\nrule\nstart: A B C\nend\n", file: "grammar.y").parse
    Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
  end

  def source
    entries = ENTRIES.map { |tokens, id, state| "sentence: #{tokens}\n## #{id}\n# state: #{state}\n| Text.\nend\n" }
    ["# ibex-messages v2\n", *entries].join("\n")
  end

  def parse(text) = Ibex::ErrorMessages.parse(text, file: "grammar.messages")

  def rows(document) = document.entries.map { |entry| [entry.error_id, entry.status, entry.state] }
end
