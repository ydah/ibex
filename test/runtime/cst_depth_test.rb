# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/runtime/cst"

class CSTDepthTest < Minitest::Test
  DEPTH = 12_000
  GRAMMAR = <<~'IBEX'
    class DeepCSTParser
    pragma cst
    token WORD
    lexer
      skip /\s+/
      WORD /[a-z]+/
    end
    rule
    start: list
    list: WORD | list WORD
    end
  IBEX

  def test_left_recursive_lists_do_not_use_the_ruby_stack
    source = "word " * DEPTH
    root = parse(source)
    changed = parse(source.sub("word", "other"))

    assert_equal DEPTH + 1, root.tokens.length
    assert_equal "word", root.first_token.text
    assert_empty root.each_error.to_a
    assert_equal root, parse(source)
    refute_equal root, changed
    assert_equal [[0, 4, "other"]], edits(root, changed)
  end

  def test_editing_and_incremental_sessions_do_not_use_the_ruby_stack
    source = "word " * DEPTH
    root = parse(source)
    token = root.tokens.fetch(DEPTH / 2)
    editor = Ibex::Runtime::CST::SyntaxEditor.new(root).replace(token, parse("word other").tokens.fetch(1))
    session = parser_class.incremental_session(Ibex::Runtime::CST::SourceText.new(source))
    edit = Ibex::Runtime::CST::TextEdit.new(start: 5 * (DEPTH / 2), delete_length: 4, insert_text: "other")
    expected = parse("#{'word ' * (DEPTH / 2)}other #{'word ' * ((DEPTH / 2) - 1)}")

    assert_operator expected, :==, editor.apply
    assert_operator expected, :==, session.edit([edit]).syntax_root
    refute_predicate session, :last_full_fallback?
    assert_same root, Ibex::Runtime::CST::SyntaxRewriter.new.rewrite(root)
  end

  def test_deep_trees_round_trip_through_serialization
    [40, 60, 2_000].each do |length|
      root = parse("word " * length)
      json = dump(root)

      assert_equal root.green, Ibex::Runtime::CST::Serialize.load(json).green_root
      assert_equal json, Thread.new { dump(root) }.value
    end
    error = assert_raises(Ibex::Runtime::CST::SerializationError) { dump(parse("word " * DEPTH)) }

    assert_equal "CST nesting exceeds 10000 JSON levels", error.message
  end

  def test_the_deepest_tree_that_is_written_can_be_read
    longest = 4_997
    root = parse(" #{'word ' * longest}")
    json = dump(root)
    bytes = json.sub(/("l":\[\[\d+,)" "/, '\1{"b64":"/w=="}')

    assert_equal root.green, Ibex::Runtime::CST::Serialize.load(json).green_root
    assert_equal bytes, Ibex::Runtime::CST::Serialize.dump(Ibex::Runtime::CST::Serialize.load(bytes))
    refute_equal json, bytes
    assert_raises(Ibex::Runtime::CST::SerializationError) { dump(parse("word " * (longest + 1))) }
  end

  def test_the_depth_does_not_count_the_nodes_beside_each_other
    json = dump(parse("word " * 3_000))
    kind = json[/"k":(\d+),"f":0,"c"/, 1]
    wrapped = json.gsub(/\{"k":\d+,"f":\d+,"e"[^{}]*\}/) { |token| "{\"k\":#{kind},\"f\":0,\"c\":[#{token}]}" }

    assert_equal wrapped, Ibex::Runtime::CST::Serialize.dump(Ibex::Runtime::CST::Serialize.load(wrapped))
  end

  def test_walk_enters_and_leaves_every_element_in_source_order
    events = []
    parse("a b").walk { |event, element| events << [event, element.kind_name] }

    assert_equal(
      [%i[enter source_file], %i[enter start], %i[enter list], %i[enter list], %i[enter WORD], %i[leave WORD],
       %i[leave list], %i[enter WORD], %i[leave WORD], %i[leave list], %i[leave start], %i[enter $eof],
       %i[leave $eof], %i[leave source_file]].map { |event, name| [event, name.to_s] },
      events
    )
  end

  private

  def parse(source) = parser_class.new.parse_with_syntax(source).syntax_root

  def dump(root)
    tables = parser_class.parser_tables
    Ibex::Runtime::CST::Serialize.dump(
      root, grammar_digest: tables.fetch(:grammar_digest), table_format: tables.fetch(:format_version),
            state_count: tables.fetch(:state_count), production_count: tables.fetch(:production_count)
    )
  end

  def edits(before, after)
    Ibex::Runtime::CST::Diff.text_edits(before, after).map { |edit| [edit.start, edit.delete_length, edit.insert_text] }
  end

  def parser_class
    @parser_class ||= begin
      ast = Ibex::Frontend::Parser.new(GRAMMAR, file: "deep.y").parse
      automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
      container = Module.new
      container.module_eval(Ibex::Codegen::Ruby.new(automaton).generate, "deep.rb")
      container.const_get(:DeepCSTParser)
    end
  end
end
