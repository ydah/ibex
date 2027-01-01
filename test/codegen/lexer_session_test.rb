# frozen_string_literal: true

require_relative "../test_helper"
require "stringio"

# Follows one generated lexer through several inputs, lexer states, and mistakes in lexer actions.
class LexerSessionTest < Minitest::Test
  GRAMMAR = <<~'GRAMMAR'
    class SessionLexer
    pragma extended
    token WORD QUOTE TEXT NOTHING
    lexer
      skip /[ \n]+/
      WORD /[a-zé\n]*[a-zé]/
      on '"' { push_state :STRING; emit :QUOTE }
      on '-' { skip }
      on '~' { emit :NOTHING, nil }
      on '^' { pop_state; emit :QUOTE }
      on '!' { push_state :MISSING }
      on '?' { 1 }
      state STRING do
        TEXT /[a-z]+/ { |text| text.to_sym }
        on '>' { self.lexer_state = :RAW; skip }
        on '"' { pop_state; emit :QUOTE, lexeme * 2 }
      end
      state RAW do
        TEXT /[^"]+/
        on '"' { pop_state; emit :QUOTE }
      end
    end
    rule
    start: tokens
    tokens: { result = [] } | tokens token { result = val[0] << val[1] }
    token: WORD | QUOTE | TEXT | NOTHING { result = [val[0]] }
    end
  GRAMMAR

  SYNTAX_GRAMMAR = <<~'GRAMMAR'
    class SyntaxLexer
    pragma cst
    token NUM
    lexer
      skip /[ ]+/
      skip /#[a-z]*/ { |text| text }
      on ',' { skip }
      NUM /\d+/
    end
    rule
    start: NUM NUM
    end
  GRAMMAR

  def setup
    @parser = build(GRAMMAR, :SessionLexer)
  end

  def test_actions_choose_the_value_the_state_and_what_to_skip
    assert_equal ["a", '"', :b, '""', "c", [nil]], @parser.parse('a - "b" c ~')
  end

  def test_replacing_the_state_keeps_the_states_below_it
    assert_equal ['"', "a > b", '"', "c"], @parser.parse('">a > b"c')
    assert_equal :INITIAL, @parser.lexer_state
  end

  def test_a_new_input_starts_from_the_beginning_after_a_failure
    error = assert_raises(Ibex::Runtime::ParseError) { @parser.parse("a\n \"b 1") }
    assert_equal :STRING, @parser.lexer_state
    assert_equal [2, 4], error.location.values_at(:line, :column)

    assert_equal ["b"], @parser.parse("b")
    error = assert_raises(Ibex::Runtime::ParseError) { @parser.parse("b 1") }
    assert_equal [1, 3, 2], error.location.values_at(:line, :column, :start_byte)
  end

  def test_an_unmatched_input_is_quoted_up_to_sixteen_characters
    error = assert_raises(Ibex::Runtime::ParseError) { @parser.parse("a 0123456789abcdefghij", file: "long.txt") }

    assert_equal "0123456789abcdef", error.token_value
    assert_includes error.message, "long.txt:1:3"
    assert_includes error.message, 'no lexer rule matches "0123456789abcdef" in state INITIAL'
  end

  def test_locations_continue_after_a_token_with_several_lines
    { "ab\ncd ef" => [6, 8, 4], "éb\ncé ef" => [8, 10, 5] }.each do |source, (*bytes, byte_column)|
      @parser.lex(source)
      tokens = Array.new(3) { @parser.next_token.last }

      assert_equal [1, 1, 2, 3], tokens[0].values_at(:line, :column, :end_line, :end_column), source
      assert_equal [2, 4, 2, 6], tokens[1].values_at(:line, :column, :end_line, :end_column), source
      assert_equal bytes, tokens[1].values_at(:start_byte, :end_byte), source
      assert_equal [byte_column, byte_column + 2], tokens[1].values_at(:byte_column, :end_byte_column), source
      assert_equal [2, 6, bytes.last], tokens[2].values_at(:line, :column, :start_byte), source
    end
  end

  def test_mistakes_in_lexer_actions_are_reported
    error = assert_raises(Ibex::Runtime::ParseError) { @parser.parse("a ?") }
    assert_equal "(input):1:3: the action of an on rule called neither emit nor skip", error.message
    error = assert_raises(Ibex::Runtime::ParseError) { @parser.parse("^") }
    assert_match(/cannot pop the INITIAL/, error.message)
    assert_match(/unknown lexer state :MISSING/, assert_raises(ArgumentError) { @parser.parse("!") }.message)
  end

  def test_a_skip_rule_that_matches_no_text_does_not_stop_the_lexer
    grammar = "class EmptySkip\npragma extended\ntoken WORD\nlexer\n  skip /-*(?=[b!])/\n  WORD /[a-z]+/\nend\n" \
              "rule\nstart: WORD WORD\nend\n"
    parser = build(grammar, :EmptySkip)
    lexer = parser.lex("a--b!")

    assert_equal([[:WORD, "a"], [:WORD, "b"]], Array.new(2) { lexer.next_token.first(2) })
    error = assert_raises(Ibex::Runtime::ParseError) { lexer.next_token }
    assert_equal "(input):1:5: no lexer rule matches \"!\" in state INITIAL\na--b!\n    ^", error.message
  end

  def test_an_error_at_the_end_of_the_input_names_the_lexer_state_and_shows_the_line
    parser = build(<<~GRAMMAR, :Quoted)
      class Quoted
      pragma extended
      token TEXT
      lexer
        skip /\\s+/
        on "'" { push_state :STRING; skip }
        state STRING do
          on "'" { pop_state; emit :TEXT }
          skip /[^']+/
        end
      end
      rule
      start: TEXT TEXT
      end
    GRAMMAR

    { "'a' 'b" => "1:7: unexpected $eof in lexer state STRING; expected TEXT (nil)\n'a' 'b\n      ^",
      "'a'" => "1:4: unexpected $eof; expected TEXT (nil)\n'a'\n   ^",
      "'a'\n" => "2:1: unexpected $eof; expected TEXT (nil)" }.each do |text, message|
      [text, StringIO.new(text)].each do |source|
        assert_equal "(input):#{message}", assert_raises(Ibex::Runtime::ParseError) { parser.parse(source) }.message
      end
    end
  end

  def test_unusable_inputs_are_rejected
    assert_match(/call parse or lex before/, assert_raises(Ibex::Runtime::ParseError) { @parser.next_token }.message)
    assert_match(/must be a String, IO, or Fiber/, assert_raises(ArgumentError) { @parser.parse(42) }.message)
    number_reader = Object.new
    def number_reader.read(_size) = 42
    assert_match(/chunks must be Strings/, assert_raises(TypeError) { @parser.parse(number_reader) }.message)
    assert_raises(ArgumentError) { Ibex::Runtime::LexerInput.new("a", chunk_size: 0) }
  end

  def test_a_syntax_tree_keeps_text_that_actions_skip
    parser = build(SYNTAX_GRAMMAR, :SyntaxLexer)
    source = "1 #a,#b 2 ,"
    syntax = parser.parse_syntax(source)

    assert_empty syntax.diagnostics
    assert_equal source, syntax.syntax_root.to_source
  end

  def test_an_io_is_read_in_chunks_of_the_given_size
    sizes = []
    io = StringIO.new("abcdefgh")
    io.define_singleton_method(:read) { |size| super(size).tap { sizes << size } }
    input = Ibex::Runtime::LexerInput.new(io, chunk_size: 3)

    assert input.read_more?
    assert_equal ["abc", [3]], [input.buffer, sizes]
    input.consume("ab")
    assert_raises(ArgumentError) { input.consume("x") }
    assert input.read_more?
    assert_equal "cdef", input.buffer
    assert input.read_more?
    refute input.read_more?
    assert_predicate input, :eof?
  end

  private

  def build(source, name)
    ast = Ibex::Frontend::Parser.new(source, file: "session.y").parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
    namespace = Module.new
    namespace.module_eval(Ibex::Codegen::Ruby.new(automaton).generate, "session.rb", 1)
    namespace.const_get(name).new
  end
end
