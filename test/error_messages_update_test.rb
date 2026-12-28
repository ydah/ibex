# frozen_string_literal: true

require_relative "test_helper"

class ErrorMessagesUpdateTest < Minitest::Test
  RULES = "s: A B | A C"
  # The tokens `A B` complete the sentence, so the last entry reaches the state after them.
  GENERATED = [
    [:active, 0, %w[B], "E0001", nil], [:active, 1, %w[A B A], "E0002", nil], [:active, 2, %w[A A], "E0003", nil]
  ].freeze

  def test_a_new_file_has_one_entry_for_each_state
    result = update(nil)

    assert_equal GENERATED, entries(result)
    assert_equal ["E0001 state 0: B", "E0002 state 1: A B A", "E0003 state 2: A A"], result.uncovered
    assert_empty result.unreachable + result.moved + result.unresolved
    assert_equal result.source, update(result.source).source
    assert_empty update(result.source).uncovered
  end

  def test_new_ids_follow_the_largest_known_id
    result = update(v2("sentence: A A\n## E0041\n| second\nend", "sentence: B\n## E0007\n| first\nend"))

    assert_equal [[:active, 0, %w[B], "E0007", "first"], [:active, 1, %w[A B A], "E0042", nil],
                  [:active, 2, %w[A A], "E0041", "second"]], entries(result)
    assert_equal ["E0042 state 1: A B A"], result.uncovered
  end

  def test_entries_are_sorted_by_status_state_and_id
    source = v2("legacy-state: 7\n## E0009\n| old\nend", "legacy-state: 6\n## E0012\n| older\nend",
                "sentence: A B\n## E0007\n# state: 5\n| gone\nend",
                "sentence: C\n## E0006\n| other\nend", "sentence: B\n## E0005\n# state: 2\n| first\nend")
    result = update(source)

    ids = entries(result).map { |entry| entry.fetch(3) }
    assert_equal %w[E0005 E0006 E0013 E0014 E0007 E0012 E0009], ids
    assert_equal ["E0007: A B"], result.unreachable
    assert_equal ["E0005: state 2 -> 0"], result.moved
  end

  def test_legacy_states_get_sentences_and_ids
    result = update("# ibex-messages v1\nstate 9\n| nine\nend\nstate 7\n| seven\nend\nstate 2\n| second\nend\n")

    assert_equal [[:active, 0, %w[B], "E0001", nil], [:active, 1, %w[A B A], "E0002", nil],
                  [:active, 2, %w[A A], "E0003", "second"],
                  [:removed, 7, nil, "E0004", "seven"], [:removed, 9, nil, "E0005", "nine"]], entries(result)
    assert_equal ["E0001 state 0: B", "E0002 state 1: A B A"], result.uncovered
    assert_equal ["E0004: legacy state 7", "E0005: legacy state 9"], result.unreachable
  end

  # An update keeps both messages, so only the author can choose between them.
  def test_two_messages_for_one_state_are_named
    source = v2("sentence: B\n## E0001\n| first\nend", "sentence: C\n## E0002\n| second\nend")
    error = assert_raises(Ibex::Error) { messages(source) }

    assert_equal "m:6:1: messages E0001 and E0002 reach the same error state 0; keep one of them", error.message
    assert_equal({ 0 => "first" }, messages(source.sub("| second\n", "")))
  end

  def test_repeated_updates_keep_every_character_of_a_message
    ast = Ibex::Frontend::Parser.new("class P\nrule\nstart: TOKEN\nend\n", file: "grammar.y").parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
    written = { "\\" => "\\\\", "\t" => "\\t", "\r" => "\\r", "\n" => "\n| " }
    characters = [*written.keys, "t", "n", "|", "#", " ", "é"]
    random = Random.new(5)
    50.times do
      message = ["a", *Array.new(8) { characters.sample(random: random) }, "b"].join
      source = Ibex::ErrorMessages.update(automaton).source
                                  .sub(/^# Add one.*$/) { "| #{message.gsub(/[\\\t\r\n]/, written)}" }
      2.times do
        document = Ibex::ErrorMessages.parse(source, file: "grammar.messages")
        assert_equal message, document.entries.first.message
        source = Ibex::ErrorMessages.update(automaton, existing: document).source
      end
    end
  end

  private

  def update(source)
    Ibex::ErrorMessages.update(automaton, existing: source && Ibex::ErrorMessages.parse(source, file: "m"))
  end

  def messages(source)
    Ibex::ErrorMessages.messages_for(Ibex::ErrorMessages.parse(source, file: "m"), automaton, file: "m")
  end

  def entries(result)
    Ibex::ErrorMessages.parse(result.source, file: "m").entries.map do |entry|
      [entry.status, entry.state, entry.sentence, entry.error_id, entry.message]
    end
  end

  def v2(*entries) = "# ibex-messages v2\n#{entries.join("\n")}\n"

  def automaton
    @automaton ||= begin
      ast = Ibex::Frontend::Parser.new("class P\nrule\n#{RULES}\nend\n", file: "g.y").parse
      Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
    end
  end
end
