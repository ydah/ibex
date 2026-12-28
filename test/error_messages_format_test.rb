# frozen_string_literal: true

require_relative "test_helper"

class ErrorMessagesFormatTest < Minitest::Test
  def test_v1_errors_name_the_line_and_column
    opening = "expected `state N`, `removed N`, a comment, or a blank line"
    {
      "  state x\nend" => [2, 3, opening], "\n# note\nmessage" => [4, 1, opening],
      "state 0\nend\n  removed 00\nend" => [4, 3, "duplicate state 0; first declared at line 2"],
      "\nstate 5\n| text" => [3, 1, "unterminated state 5 entry"],
      "\nremoved 5" => [3, 1, "unterminated removed 5 entry"],
      "\nstate 5\n|\n|  \nend" => [3, 1, "message for state 5 must not be empty"],
      "state 5\n  text\nend" => [3, 3, "expected a `| ` message line, a comment, a blank line, or `end`"],
      "state 5\n| ab\\\nend" => [3, 5, "trailing backslash in message line"],
      "state 5\n|ab\\qc\nend" => [3, 4, "unknown escape \\q"]
    }.each { |body, (line, column, message)| assert_message_error(1, body, line, column, message) }
    assert_equal "m:1:1: expected \"# ibex-messages v2\" or \"# ibex-messages v1\"", parse_error("state 0\nend\n")
    assert_equal "m:1:1: expected \"# ibex-messages v2\" or \"# ibex-messages v1\"", parse_error("")
  end

  def test_v2_errors_name_the_line_and_column
    opening = "expected `sentence: TOKENS`, `unreachable: TOKENS`, or `legacy-state: N`"
    metadata = "expected metadata, a `| ` message line, a comment, or `end`"
    {
      "\n  bad" => [3, 3, opening], "legacy-state: x" => [2, 1, opening], "## E0001" => [2, 1, opening],
      "\nsentence: A\n## E0001" => [3, 1, "unterminated error-sentence entry"],
      "\nsentence: A\nend" => [3, 1, "missing `## E0001` error id"],
      "\nsentence: A\n## E0001\n|\n|  \nend" => [3, 1, "message must not be empty"],
      "sentence: A\n## E0001\n  ## E0002\nend" => [4, 3, "duplicate error id"],
      "sentence: A\n## E0001\n  text\nend" => [4, 3, metadata],
      "sentence: A\n## E0001\n| ab\\q\nend" => [4, 5, "unknown escape \\q"],
      "sentence: A\n## E0001\n|ab\\\nend" => [4, 4, "trailing backslash in message line"],
      "\nsentence:  \n## E0001\nend" => [3, 1, "error sentence must contain at least one token"],
      "unreachable:  A '+'B" => [2, 20, "quoted token must be followed by whitespace"],
      "sentence: A '+ B" => [2, 17, "unterminated quoted token"],
      "sentence: 'a\\'" => [2, 15, "unterminated quoted token"],
      "sentence: A\n## E0001\nend\nunreachable:  A\n## E0002\nend" =>
        [5, 1, "duplicate sentence; first declared at line 2"],
      "legacy-state: 7\n## E0001\nend\nlegacy-state: 07\n## E0002\nend" =>
        [5, 1, "duplicate sentence; first declared at line 2"]
    }.each { |body, (line, column, message)| assert_message_error(2, body, line, column, message) }
  end

  def test_v2_entries_that_differ_in_one_part_are_separate
    document = Ibex::ErrorMessages.parse(<<~MESSAGES, file: "m")
      # ibex-messages v2
      sentence: A 'b \\' c'\tD
      ## E0001
      |first
      |  second
      end
      sentence: A
      ## E0002
      # entry: other
      # state: 010
      end
      sentence: A
      ## E0003
      end
      unreachable: "x"
      ## E0004
      end
      legacy-state: 012
      ## E12345
      end
    MESSAGES
    expected = [
      [["A", "'b \\' c'", "D"], "E0001", nil, nil, :active, "first\n second", 2],
      [["A"], "E0002", "other", 10, :active, nil, 7], [["A"], "E0003", nil, nil, :active, nil, 12],
      [['"x"'], "E0004", nil, nil, :unreachable, nil, 15], [nil, "E12345", nil, 12, :removed, nil, 18]
    ]
    assert_equal expected, (document.entries.map do |entry|
      [entry.sentence, entry.error_id, entry.entry, entry.state, entry.status, entry.message, entry.line]
    end)
  end

  private

  def assert_message_error(version, body, line, column, message)
    assert_equal "m:#{line}:#{column}: #{message}", parse_error("# ibex-messages v#{version}\n#{body}\n"), body
  end

  def parse_error(source)
    assert_raises(Ibex::Error, source) { Ibex::ErrorMessages.parse(source, file: "m") }.message
  end
end
