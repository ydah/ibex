# frozen_string_literal: true

require_relative "../test_helper"
require "stringio"
require "tempfile"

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
  PREFIX_GRAMMAR = <<~'IBEX'
    class InputLexer
    pragma extended
    token KEYWORD NAME NUM SYMBOL QUOTED
    lexer
      skip /\s+/
      skip /\/\*.*?\*\//m
      KEYWORD /(?:if|do)(?!\w)/
      NAME /[a-z]\w*/
      NUM /\d+(?:\.\d+)?/
      SYMBOL /[^\s\w]/
      QUOTED /(['"])(?:(?!\1).)*\1/
    end
    rule
    start: item*
    item: KEYWORD | NAME | NUM | SYMBOL | QUOTED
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
    source = "猫 1\n\"日本😀語\"\n終é"
    expected = tokens(parser_class, source)

    assert_equal(["猫", "1", "\"日本😀語\"", "終é"], expected.filter_map { |token| token.fetch(1) })
    (1..(source.bytesize + 1)).each do |size|
      assert_equal expected, tokens(parser_class, chunked_io(source, size)), "chunk size #{size}"
    end
  end

  def test_a_shorter_match_at_the_end_of_a_chunk_is_not_final
    [PREFIX_GRAMMAR, PREFIX_GRAMMAR.lines.grep_v(%r{QUOTED /}).join].each do |grammar|
      parser_class = build(grammar)
      source = "1.5 /* a b */ if iffy 2. do/* 'c */'d' /* \"e"
      expected = tokens(parser_class, source)
      (1..(source.bytesize + 1)).each do |size|
        assert_equal expected, tokens(parser_class, chunked_io(source, size)), "chunk size #{size}"
      end
    end
  end

  def test_tokens_are_ready_before_the_input_ends
    lexer = build(PREFIX_GRAMMAR.lines.grep_v(%r{QUOTED /}).join).new
    lexer.lex(Fiber.new do
      Fiber.yield("do 1.5 /* a */ x\n")
      flunk("the lexer read too far")
    end)

    assert_equal(["do", "1.5"], Array.new(2) { lexer.next_token.fetch(1) })
  end

  def test_io_that_is_not_valid_utf8_stays_bytes
    parser_class = build(BYTES_GRAMMAR)
    source = "a \"猫\" \"\xFF\" b".b
    (1..(source.bytesize + 1)).each do |size|
      values = tokens(parser_class, chunked_io(source, size)).filter_map { |token| token.fetch(1) }

      assert_equal ["a", "\"猫\"".b, "\"\xFF\"".b, "b"], values.map(&:b), "chunk size #{size}"
    end
  end

  def test_a_file_gives_the_same_tokens_as_its_text
    parser_class = build(BYTES_GRAMMAR)
    long = "a \"猫\"\n" * 4000
    Tempfile.create("ibex-lexer") do |file|
      ["", "a", "a \"猫\" b", long, "#{long}\"\xFF\" b"].each do |source|
        File.binwrite(file.path, source)
        [0, source.byteslice(0, 2).bytesize].each do |start|
          actual = File.open(file.path, "r:UTF-8") do |io|
            io.seek(start)
            tokens(parser_class, io).map { |token| token.fetch(1)&.b }
          end
          rest = source.byteslice(start..)
          expected = tokens(parser_class, chunked_io(rest, 5000)).map { |token| token.fetch(1)&.b }

          assert_equal expected, actual, "#{source.bytesize} bytes from #{start}"
        end
      end
    end
  end

  def test_the_end_of_an_io_is_found_without_another_read
    reader, writer = IO.pipe
    writer.write("a b")
    writer.close
    [reader, StringIO.new("a b")].each do |source|
      input = Ibex::Runtime::LexerInput.new(source)

      assert_equal [true, true, "a b"], [input.read_more?, input.eof?, input.buffer]
    end
  ensure
    reader&.close
  end

  def test_text_that_is_not_valid_utf8_is_reported_where_it_is
    parser_class = build(BYTES_GRAMMAR.sub("[a-z]+", "[[:alpha:]]+"))
    ["a é \"b\" \xFF c", "a é \"b\" \xC3"].each do |source|
      error = assert_raises(Ibex::Runtime::ParseError) { tokens(parser_class, StringIO.new(source)) }

      assert_match(/\Ainput:1:9: input is not valid UTF-8: /, error.message)
    end
    error = assert_raises(Ibex::Runtime::ParseError) { tokens(parser_class, StringIO.new("é".b)) }
    assert_match(/no lexer rule matches/, error.message)
  end

  def test_a_binary_io_stays_bytes
    source = "a \"猫\" b".b
    values = tokens(build(BYTES_GRAMMAR), StringIO.new(source)).filter_map { |token| token.fetch(1) }

    assert_equal ["a", "\"猫\"".b, "b"], values
  end

  def test_only_lines_of_the_input_have_text
    input = Ibex::Runtime::LexerInput.new("one\r\ntwo")

    assert_equal(["one", "two", ""], [1, 2, 3].map { |line| input.source_line(line) })
    [0, -1].each { |line| assert_raises(ArgumentError) { input.source_line(line) } }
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
