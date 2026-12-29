# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/runtime/cst"

# Checks how much of the old tree an incremental session keeps, before and after the edited text.
class CSTSubtreeReuseTest < Minitest::Test
  CST = Ibex::Runtime::CST
  LEXER = <<~GRAMMAR
    pragma cst
    token NUM ID PLUS SEMI LB RB COMMA AT
    lexer
      skip /[[:space:]]+/
      skip /#[^\\n]*/
      NUM /[0-9]+/
      ID /[a-z]+/
      PLUS '+'
      SEMI ';'
      LB '{'
      RB '}'
      COMMA ','
      AT '@'
    end
    rule
  GRAMMAR
  ITEMS = <<~GRAMMAR.freeze
    class ReuseParser
    #{LEXER}
    start: items
    items: | items item
    item: NUM SEMI
    end
  GRAMMAR
  # `label` can be empty, so a statement can start with a reduction that reads the next token.
  BLOCKS = <<~GRAMMAR.freeze
    class ReuseParser
    #{LEXER}
    start: block
    block: | block statement
    statement: label sum SEMI | label LB block RB | names SEMI
    label: | AT NUM
    names: ID COMMA ID | names COMMA ID
    sum: term | sum PLUS term
    term: NUM | NUM LB sum RB
    end
  GRAMMAR
  BLOCK_SOURCE = "@1 { 2; 3 + 4{5} + 6; a, b, c; } # x\n @7 8; { { 9 + 1; } a, b; @2 {} }\n3 + 4 + 5;"

  # An item has 3 elements, and a list of items has 1 more for each item and 1 for the empty list.
  # The item before the edit is parsed again because the token after it changed.
  def test_items_on_both_sides_of_an_edit_are_kept
    parser_class = build(ITEMS)
    [[1, "99"], [0, "7;"], [2, ""]].each do |deleted, inserted|
      6.times do |index|
        session = open_session(parser_class, "1;2;3;4;5;6;")
        edit(session, index * 2, deleted, inserted)

        before = index > 1 ? 1 + ((index - 1) * 4) : 0
        after = deleted.zero? ? 6 - index : 5 - index
        assert_equal before + (after * 3), session.last_blender.reused_descendants, session.source_text.text
        assert_like_a_new_session(parser_class, session)
      end
    end
  end

  def test_items_between_two_edits_are_kept
    parser_class = build(ITEMS)
    session = open_session(parser_class, "1;2;3;4;5;6;")
    session.edit([0, 10].map { |start| CST::TextEdit.new(start: start, delete_length: 2, insert_text: "") })

    assert_equal "2;3;4;5;", session.result.syntax_root.to_source
    assert_equal 9, session.last_blender.reused_descendants
    assert_like_a_new_session(parser_class, session)
  end

  # Swapping nodes of one kind keeps the input valid, so every edit can reuse subtrees.
  def test_random_valid_edits_give_the_tree_of_a_new_session
    parser_classes = %i[leading balanced].map { |policy| build(BLOCKS, cst_trivia: policy) }
    random = Random.new(1)
    reused = Hash.new(0)
    30.times do |index|
      parser_class = parser_classes.fetch(index % 2)
      session = open_session(parser_class, BLOCK_SOURCE)
      15.times do
        edit(session, *swap(session, random))
        assert_like_a_new_session(parser_class, session)
        reused[session.last_blender.reused_descendants.positive?] += 1
      end
    end
    assert_operator reused[true], :>, 300
  end

  private

  def swap(session, random)
    nodes = session.result.syntax_root.descendants.grep(CST::SyntaxNode).group_by(&:kind).values.sample(random: random)
    target, replacement = Array.new(2) { nodes.sample(random: random) }
    replacement = nodes.min_by { |node| node.to_source.bytesize } if session.source_text.bytesize > 200
    [target.full_span.first, target.full_span.size, replacement.to_source]
  end

  def edit(session, start, delete_length, insert_text)
    session.edit([CST::TextEdit.new(start: start, delete_length: delete_length, insert_text: insert_text)])
  end

  def assert_like_a_new_session(parser_class, session)
    text = session.source_text.text
    fresh = open_session(parser_class, text)
    assert_equal fresh.result.syntax_root.green, session.result.syntax_root.green, text
    assert_empty fresh.result.diagnostics, text
    assert_empty session.result.diagnostics, text
    assert_equal fresh.parse_memo.left_states, session.parse_memo.left_states, text
    %i[tokens offsets states].each do |name|
      assert_equal fresh.token_memo.public_send(name), session.token_memo.public_send(name), text
    end
  end

  def open_session(parser_class, text)
    CST::IncrementalParseSession.new(parser_class, CST::SourceText.new(text))
  end

  def build(source, **options)
    ast = Ibex::Frontend::Parser.new(source, file: "reuse.y").parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
    namespace = Module.new
    namespace.module_eval(Ibex::Codegen::Ruby.new(automaton, **options).generate, "reuse.rb", 1)
    namespace.const_get(:ReuseParser)
  end
end
