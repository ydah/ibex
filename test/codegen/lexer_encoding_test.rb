# frozen_string_literal: true

require_relative "../test_helper"
require "stringio"

class LexerEncodingTest < Minitest::Test
  GRAMMAR = <<~'GRAMMAR'
    class EncodingLexer
    pragma extended
    pragma cst
    token WORD
    lexer
      skip /[ \n]+/
      WORD /[a-zあ-ん]+/
    end
    rule
    start: WORD WORD { result = val }
    end
  GRAMMAR

  def test_invalid_input_is_a_parse_error_at_the_invalid_text
    parser = build(<<~GRAMMAR)
      class EncodingLexer
      pragma extended
      pragma cst
      token WORD
      lexer
        skip /[ \\n]+/
        WORD /[a-zあ-ん]+/
      end
      rule
      start: WORD WORD { result = val }
      end
    GRAMMAR
    source = "あい\n う\xFF"

    [source, StringIO.new(source), StringIO.new(source.b)].each do |input|
      result = parser.new.parse_with_syntax(input, file: "input.txt")

      assert_equal ['input.txt:2:3: input is not valid UTF-8: "\xFF"'], result.diagnostics.map(&:message)
      assert_equal source.b, result.syntax_root.to_source
    end
    error = parser.new.parse_with_syntax("あい".encode("Shift_JIS")).diagnostics.fetch(0)
    assert_equal "(input):1:1: a lexer rule cannot match Shift_JIS input", error.message
  end

  def test_syntax_only_parsing_reads_the_same_characters_as_parsing
    parser = build(GRAMMAR)
    parsed = parser.new.parse_with_syntax("あい\n う")
    result = parser.new.parse_syntax("あい\n う")

    assert_empty result.diagnostics
    assert_equal parsed.syntax_root.green, result.syntax_root.green
    failure = parser.new.parse_syntax("あい !").diagnostics.fetch(0)
    assert_equal [1, 4], failure.location.values_at(:line, :column)
  end

  def test_an_incremental_session_accepts_edits_with_characters
    session = build(GRAMMAR).syntax_session("a b", execution_profile: :trusted_application_code)
    result = session.apply_edits(
      [Ibex::Runtime::CST::TextEdit.new(start: 2, delete_length: 1, insert_text: "あ")]
    )

    assert_empty result.diagnostics
    assert_equal "a あ".b, result.syntax_root.to_source
  end

  private

  def build(source)
    generated = Ibex::Codegen::Ruby.new(automaton(source)).generate
    container = Module.new
    container.module_eval(generated, "generated_lexer.rb")
    class_name = source[/\Aclass\s+([A-Za-z0-9_:]+)/, 1]
    container.const_get(class_name)
  end

  def automaton(source)
    ast = Ibex::Frontend::Parser.new(source, file: "lexer_codegen.y", mode: :extended).parse
    grammar = Ibex::Normalizer.new(ast, mode: :extended).normalize
    Ibex::LALR::Builder.new(grammar).build
  end

  def handwritten_locations(source)
    scanner = StringScanner.new(source)
    %i[NUM WORD].map do |_token|
      scanner.skip(/\s+/)
      start = scanner.pos
      scanner.scan(/\d+|[a-z]+/) || raise("handwritten lexer failed")
      finish = scanner.pos
      start_prefix = source.byteslice(0, start)
      finish_prefix = source.byteslice(0, finish)
      line = start_prefix.count("\n") + 1
      end_line = finish_prefix.count("\n") + 1
      {
        file: "same.txt", line: line, column: start_prefix.rpartition("\n").last.length + 1,
        end_line: end_line, end_column: finish_prefix.rpartition("\n").last.length + 1,
        start_byte: start, end_byte: finish, source_line: source.lines.fetch(line - 1).chomp
      }
    end
  end

  def location_projection(location)
    location.slice(:file, :line, :column, :end_line, :end_column, :start_byte, :end_byte, :source_line)
  end
end
