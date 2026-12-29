# frozen_string_literal: true

require_relative "../test_helper"

class LexerTest < Minitest::Test
  def tokenize(source)
    Ibex::Frontend::Lexer.new(source, file: "fixture.y").tokenize
  end

  def actions(source)
    tokenize("class P\nrule\nx : X { #{source} }\nend\n").select { |token| token.type == :action }.map(&:value)
  end

  def test_tokenizes_declarations_rules_comments_and_locations
    source = <<~GRAMMAR
      class Demo::Parser < Base # comment
      token INT '+' /* block */
      rule
      expr : INT | { result = 0 } ;
      end
    GRAMMAR
    tokens = tokenize(source)
    expected_types = %i[
      identifier identifier scope identifier < identifier identifier identifier literal identifier identifier
      : identifier | action ; identifier eof
    ]
    assert_equal expected_types, tokens.map(&:type)
    int = tokens.find { |token| token.value == "INT" }
    assert_equal({ file: "fixture.y", line: 2, column: 7 }, int.location.to_h)
  end

  def test_preserves_braces_inside_ruby_constructs
    cases = [
      's = "}"', "h = { a: 1 }", "r = /}/", "# } comment\nresult = 1", "s = %q(})", "c = ?}"
    ]
    cases.each { |code| assert_equal [" #{code} "], actions(code) }
  end

  def test_handles_nested_string_interpolation
    code = "s = \"\#{ { value: \"}\" } }\"; result = s"
    assert_equal [" #{code} "], actions(code)
  end

  def test_handles_basic_heredoc
    source = "text = <<~TEXT\n}\nTEXT\nresult = text"
    assert_equal [" #{source} "], actions(source)
  end

  def test_handles_quoted_and_dynamic_heredocs
    sources = [
      "text = <<-'TEXT'\n}\nTEXT\nresult = text",
      "text = <<~\"END } MARK\"\n\#{ { brace: '}' } }\nEND } MARK\nresult = text",
      "command = <<-`SHELL`\n}\nSHELL\nresult = command"
    ]
    sources.each { |source| assert_equal [" #{source} "], actions(source) }
  end

  def test_handles_multiple_heredocs_on_one_line
    source = "values = [<<~\"LEFT\", <<-'RIGHT']\n}\nLEFT\n\#{not_scanned}\nRIGHT\nresult = values"
    assert_equal [" #{source} "], actions(source)
  end

  def test_reports_unterminated_quoted_heredoc_at_its_opener
    error = assert_raises(Ibex::Error) { actions("text = <<~'TEXT'\nvalue") }
    assert_match(/fixture\.y:3:\d+: unterminated heredoc TEXT/, error.message)
  end

  def test_emits_duplicate_user_code_blocks_in_order
    tokens = tokenize("class P\nrule\nx:\nend\n---- header\nA\n---- inner\nB\n---- header\nC\n")
    blocks = tokens.select { |token| token.type == :user_code }.map(&:value)
    assert_equal [{ name: "header", code: "A\n" }, { name: "inner", code: "B\n" },
                  { name: "header", code: "C\n" }], blocks
  end

  def test_tokenizes_lexer_regular_expressions_with_escapes_classes_and_options
    tokens = tokenize("lexer\nWORD /a\\/b[\\/]c/im\nend\n")
    regexp = tokens.find { |token| token.type == :regexp }

    assert_equal "/a\\/b[\\/]c/im", regexp.value
    assert_equal({ file: "fixture.y", line: 2, column: 6 }, regexp.location.to_h)
  end

  def test_a_block_comment_does_not_end_at_its_own_star
    assert_equal [:eof], tokenize("/*/ token */").map(&:type)
    assert_equal %i[identifier eof], tokenize("/**/token").map(&:type)
  end

  def test_a_number_with_a_leading_zero_is_decimal
    assert_equal [10, 9], tokenize("010 09").map(&:value).compact
  end

  def test_reports_unterminated_lexer_regular_expression
    error = assert_raises(Ibex::Error) { tokenize("lexer\nWORD /[abc/\n") }

    assert_equal "fixture.y:2:6: unterminated regular expression", error.message
  end

  def test_reports_unterminated_constructs_with_location
    error = assert_raises(Ibex::Error) { tokenize("class P\nrule\nx: X { 'oops }\n") }
    assert_match(/fixture\.y:3:8: unterminated ' string/, error.message)

    error = assert_raises(Ibex::Error) { tokenize("class P\n/* never") }
    assert_equal "fixture.y:2:1: unterminated block comment", error.message
  end
end
