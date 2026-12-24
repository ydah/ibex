# frozen_string_literal: true

require_relative "../test_helper"
require "stringio"

class GeneratedLexerInputTest < Minitest::Test
  GRAMMAR = <<~'IBEX'
    class InputLexer
    pragma extended
    token WORD NUM QUOTED
    lexer
      skip /\s+/
      WORD /\p{L}+/
      NUM /\d+/
      QUOTED /"[^"]*"/
    end
    rule
    start: item*
    item: WORD | NUM | QUOTED
    end
  IBEX
  BYTES_GRAMMAR = GRAMMAR.sub('\p{L}', "[a-z]")

  def test_work_per_token_does_not_grow_with_the_input
    skip "allocation counts are unavailable" unless TestRuntimeCapabilities.allocation_counter?

    parser_class = build(GRAMMAR)
    small, large = [200, 2_000].map do |lines|
      parser = parser_class.new.lex("12 word\n" * lines)
      before = GC.stat[:total_allocated_objects]
      nil while parser.next_token.first
      (GC.stat[:total_allocated_objects] - before).fdiv(lines)
    end

    assert_in_delta small, large, small * 0.2
  end

  def test_utf8_io_gives_the_same_tokens_as_a_string_for_every_chunk_size
    parser_class = build(GRAMMAR)
    source = "猫 1\n\"日本語\"\n終é"
    expected = tokens(parser_class, source)

    assert_equal(["猫", "1", "\"日本語\"", "終é"], expected.filter_map { |token| token.fetch(1) })
    (1..(source.bytesize + 1)).each do |size|
      assert_equal expected, tokens(parser_class, chunked_io(source, size)), "chunk size #{size}"
    end
  end

  def test_io_that_is_not_valid_utf8_stays_bytes
    parser_class = build(BYTES_GRAMMAR)
    source = "a \"猫\" \"\xFF\" b".b
    (1..(source.bytesize + 1)).each do |size|
      values = tokens(parser_class, chunked_io(source, size)).filter_map { |token| token.fetch(1) }

      assert_equal ["a", "\"猫\"".b, "\"\xFF\"".b, "b"], values.map(&:b), "chunk size #{size}"
    end
  end

  private

  def build(source)
    ast = Ibex::Frontend::Parser.new(source, file: "input.y", mode: :extended).parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast, mode: :extended).normalize).build
    container = Module.new
    container.module_eval(Ibex::Codegen::Ruby.new(automaton).generate, "input_lexer.rb")
    container.const_get(:InputLexer)
  end

  def chunked_io(source, size)
    io = StringIO.new(source.dup.force_encoding(Encoding::UTF_8))
    io.define_singleton_method(:read) { |_length| super(size) }
    io
  end

  def tokens(parser_class, source)
    parser = parser_class.new.lex(source, file: "input")
    result = []
    loop do
      result << parser.next_token
      return result unless result.last.first
    end
  end
end
