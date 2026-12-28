# frozen_string_literal: true

require_relative "test_helper"

class ErrorMessagesTest < Minitest::Test
  def test_parses_utf8_multiline_comments_and_escapes
    document = Ibex::ErrorMessages.parse(<<~'MESSAGES', file: "grammar.messages")
      # ibex-messages v1
      # This comment is not part of the message.

      state 0
      # State-local comments are also ignored.
      | 日本語のエラー
      | path C:\\tmp\tvalue
      | # this is message text
      end

      removed 9
      | old\nmessage
      end
    MESSAGES

    active, removed = document.entries
    assert_equal [0, :active, "日本語のエラー\npath C:\\tmp\tvalue\n# this is message text"],
                 [active.state, active.status, active.message]
    assert_equal [9, :removed, "old\nmessage"], [removed.state, removed.status, removed.message]
  end

  def test_update_preserves_messages_and_moves_disappeared_states
    automaton = build_automaton
    active_state = Ibex::ErrorMessages.error_states(automaton).first.id
    existing = Ibex::ErrorMessages.parse(<<~MESSAGES, file: "grammar.messages")
      # ibex-messages v1
      state #{active_state}
      | Keep this message.
      end
      state 999
      | This state disappeared.
      end
    MESSAGES

    rendered = Ibex::ErrorMessages.render(automaton, existing: existing)
    updated = Ibex::ErrorMessages.parse(rendered, file: "grammar.messages")
    kept = updated.entries.find { |entry| entry.state == active_state }
    disappeared = updated.entries.find { |entry| entry.state == 999 }

    assert_equal :active, kept.status
    assert_equal "Keep this message.", kept.message
    assert_equal :removed, disappeared.status
    assert_equal "This state disappeared.", disappeared.message
    assert_equal updated.entries.sort_by { |entry| [entry.status == :removed ? 1 : 0, entry.state] },
                 updated.entries
    assert_includes rendered, "# expected:"
  end

  def test_expected_tokens_include_those_of_a_default_reduction
    source = "class P\nprechigh\nnonassoc '='\npreclow\nrule\ns: e END\ne: e '=' e | N\nend\n"
    ast = Ibex::Frontend::Parser.new(source, file: "expected.y").parse
    document = JSON.parse(
      Ibex::IR::Serialize.dump(Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build)
    )
    named = expected_token_lines(document)
    row = document.fetch("states").find { |state| state["actions"].values.any? { |cell| cell["type"] == "error" } }
    row["default_action"] = row["actions"].values.find { |cell| cell["type"] == "reduce" }
    row["actions"].delete_if { |_, cell| cell == row["default_action"] }

    assert_includes named, "# expected: END"
    assert_equal ["# expected: $eof, END, N"], expected_token_lines(document) - named
  end

  def test_rejects_malformed_duplicate_escape_and_invalid_utf8_with_positions
    duplicate = <<~MESSAGES
      # ibex-messages v1
      state 0
      end
      removed 0
      end
    MESSAGES
    error = assert_raises(Ibex::Error) { Ibex::ErrorMessages.parse(duplicate, file: "duplicate.messages") }
    assert_equal "duplicate.messages:4:1: duplicate state 0; first declared at line 2", error.message

    escaped = "# ibex-messages v1\nstate 0\n| bad\\q\nend\n"
    error = assert_raises(Ibex::Error) { Ibex::ErrorMessages.parse(escaped, file: "escape.messages") }
    assert_equal "escape.messages:3:6: unknown escape \\q", error.message

    malformed = "# ibex-messages v1\nstate nope\n"
    error = assert_raises(Ibex::Error) { Ibex::ErrorMessages.parse(malformed, file: "malformed.messages") }
    assert_equal "malformed.messages:2:1: expected `state N`, `removed N`, a comment, or a blank line", error.message

    invalid = "# ibex-messages v1\n".b << "\xFF"
    error = assert_raises(Ibex::Error) { Ibex::ErrorMessages.parse(invalid, file: "encoding.messages") }
    assert_equal "encoding.messages:1:1: messages file must be valid UTF-8", error.message
  end

  def test_messages_for_rejects_unknown_active_states_but_ignores_removed_states
    automaton = build_automaton
    removed_only = Ibex::ErrorMessages.parse(<<~MESSAGES, file: "grammar.messages")
      # ibex-messages v1
      removed 1000
      | archived message
      end
    MESSAGES
    assert_empty Ibex::ErrorMessages.messages_for(removed_only, automaton, file: "grammar.messages")

    document = Ibex::ErrorMessages.parse(<<~MESSAGES, file: "grammar.messages")
      # ibex-messages v1
      state 999
      | stale active message
      end
      removed 1000
      | archived message
      end
    MESSAGES

    error = assert_raises(Ibex::Error) do
      Ibex::ErrorMessages.messages_for(document, automaton, file: "grammar.messages")
    end
    assert_equal(
      "grammar.messages:2:1: unknown error state 999 for current automaton; run `ibex errors --update`",
      error.message
    )
  end

  def test_v2_sentence_keys_preserve_ids_and_classify_updates
    automaton = build_automaton
    existing = Ibex::ErrorMessages.parse(<<~MESSAGES, file: "grammar.messages")
      # ibex-messages v2
      sentence: $eof
      ## E0041
      # entry: start
      # state: 999
      | Empty input is not accepted.
      end

      sentence: OLD
      ## E0042
      # state: 8
      | This sentence disappeared.
      end
    MESSAGES

    update = Ibex::ErrorMessages.update(automaton, existing: existing)
    assert_equal ["E0041: state 999 -> 0"], update.moved
    assert_equal ["E0042: OLD"], update.unreachable
    assert_equal ["E0043 state 1: TOKEN TOKEN"], update.uncovered

    document = Ibex::ErrorMessages.parse(update.source, file: "grammar.messages")
    assert_equal 2, document.version
    assert_equal %w[E0041 E0043 E0042], document.entries.map(&:error_id)
    assert_equal(
      { 0 => { id: "E0041", message: "Empty input is not accepted." } },
      Ibex::ErrorMessages.records_for(document, automaton, file: "grammar.messages")
    )
  end

  def test_recursive_grammars_list_a_sentence_for_every_error_state
    automaton = automaton_for("class P\nrule\nstart: expr\nexpr: expr PLUS expr | LPAREN expr RPAREN | NUM\nend\n")
    search = Ibex::ErrorMessages::SentenceSearch.new(automaton)

    witnesses = search.all

    assert_equal search.targets, witnesses.keys
    assert_equal %w[NUM PLUS NUM LPAREN], witnesses.values.map(&:tokens).max_by(&:length)
    accept_state = automaton.states.find { |state| state.actions[0]&.fetch(:type) == :accept }.id
    refute_includes search.targets, accept_state
  end

  def test_merged_stacks_reach_sentences_that_exhaust_the_exact_search
    nested = "LPAREN expr RPAREN | LBRACKET expr RBRACKET | NUM"
    automaton = automaton_for("class P\nrule\nstart: expr\nexpr: #{nested} | A B C D E F G H\nend\n")
    search = Ibex::ErrorMessages::SentenceSearch.new(automaton, max_configurations: 60)

    witnesses = search.all

    assert_equal search.targets, witnesses.keys
    witnesses.each { |state, witness| assert_equal state, search.state_for(witness.tokens, entry: witness.entry) }
  end

  def test_search_stops_when_empty_reductions_never_read_a_token
    automaton = automaton_for(<<~GRAMMAR)
      class P
      rule
      s: C | q s B |
      p: C | q p A | q p r A | q q A
      q: B | s s s C | p r p A |
      r: A | C | B C C | B C B
      end
    GRAMMAR
    search = Ibex::ErrorMessages::SentenceSearch.new(automaton, max_configurations: 200)

    witnesses = search.all

    refute_empty witnesses
    witnesses.each { |state, witness| assert_equal state, search.state_for(witness.tokens, entry: witness.entry) }
  end

  def test_an_exhausted_search_reports_unresolved_states_and_keeps_legacy_messages
    automaton = automaton_for("class P\nrule\nstart: A B C D\nend\n")
    update = Ibex::ErrorMessages.update(automaton, max_configurations: 1)
    assert_equal ["E0001 state 0: B"], update.uncovered
    refute_empty update.unresolved

    state = update.unresolved.last
    legacy = Ibex::ErrorMessages.parse("# ibex-messages v1\nstate #{state}\n| Keep me.\nend\n", file: "g.messages")
    error = assert_raises(Ibex::Error) do
      Ibex::ErrorMessages.update(automaton, existing: legacy, max_configurations: 1)
    end
    assert_includes error.message, "states with messages: #{state};"
  end

  def test_v2_parser_preserves_quoted_sentence_tokens_and_metadata
    document = Ibex::ErrorMessages.parse(<<~MESSAGES, file: "grammar.messages")
      # ibex-messages v2
      sentence: NUM '+' ")"
      ## E0123
      # entry: expression
      # state: 7
      | Expected an operand.
      end
    MESSAGES

    entry = document.entries.fetch(0)
    assert_equal ["NUM", "'+'", '")"'], entry.sentence
    assert_equal ["E0123", "expression", 7, :active, "Expected an operand."],
                 [entry.error_id, entry.entry, entry.state, entry.status, entry.message]
  end

  def test_v2_parser_rejects_duplicate_ids_and_malformed_quoted_tokens
    duplicate = <<~MESSAGES
      # ibex-messages v2
      sentence: TOKEN
      ## E0001
      end
      sentence: OTHER
      ## E0001
      end
    MESSAGES
    error = assert_raises(Ibex::Error) { Ibex::ErrorMessages.parse(duplicate, file: "duplicate.messages") }
    assert_equal "duplicate.messages:5:1: duplicate error id; first declared at line 2", error.message

    malformed = "# ibex-messages v2\nsentence: '+'junk\n## E0001\nend\n"
    error = assert_raises(Ibex::Error) { Ibex::ErrorMessages.parse(malformed, file: "malformed.messages") }
    assert_equal "malformed.messages:2:14: quoted token must be followed by whitespace", error.message
  end

  private

  def expected_token_lines(document)
    table = Ibex::IR::Validator.validate(JSON.generate(document))
    Ibex::ErrorMessages.render(table).lines(chomp: true).grep(/\A# expected:/)
  end

  def build_automaton
    automaton_for("class MessageParser\nrule\nstart: TOKEN\nend\n")
  end

  def automaton_for(source)
    ast = Ibex::Frontend::Parser.new(source, file: "grammar.y").parse
    grammar = Ibex::Normalizer.new(ast).normalize
    Ibex::LALR::Builder.new(grammar).build
  end
end
