# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/runtime/cst"

class CSTNavigationTest < Minitest::Test
  CST = Ibex::Runtime::CST
  SOURCE = "é = 1\n+ 2 # end\n".b.freeze
  GRAMMAR = <<~'GRAMMAR'
    class NavigationParser
    pragma cst
    token NAME NUM
    lexer
      skip /[ \n]+/
      skip /#[^\n]*/
      NAME /[^\s\d=+]+/
      NUM /\d+/
      on '=' { emit '=' }
      on '+' { emit '+' }
    end
    rule
    start: NAME '=' sum
    sum: NUM '+' NUM
    end
  GRAMMAR

  def setup
    ast = Ibex::Frontend::Parser.new(GRAMMAR, file: "navigation.y", mode: :extended).parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast, mode: :extended).normalize).build
    namespace = Module.new
    namespace.module_eval(Ibex::Codegen::Ruby.new(automaton).generate, "navigation.rb", 1)
    @root = namespace.const_get(:NavigationParser).new.parse_syntax(SOURCE.dup.force_encoding("UTF-8")).syntax_root
  end

  def test_every_element_covers_its_own_part_of_the_source
    @root.descendants.each do |element|
      assert_equal element.full_text, SOURCE.byteslice(element.full_span)
      assert_equal element.text, SOURCE.byteslice(element.span)
    end
  end

  def test_token_at_finds_the_owner_of_every_byte
    SOURCE.bytesize.times do |offset|
      token = @root.token_at(offset)
      assert_includes token.full_span, offset
      assert_same token, @root.covering(offset..offset)
      assert_same token, @root.covering(offset...(offset + 1))
    end
    assert_nil @root.token_at(-1)
    assert_nil @root.token_at(SOURCE.bytesize)
    assert_nil @root.covering(0..SOURCE.bytesize)
  end

  def test_siblings_and_ancestors_agree_with_the_children
    nodes = [@root, *@root.descendants.grep(CST::SyntaxNode)]
    nodes.each do |node|
      node.children.each_cons(2) do |left, right|
        assert_same right, left.next_sibling
        assert_same left, right.prev_sibling
      end
      assert_nil node.children.first.prev_sibling
      assert_nil node.children.last.next_sibling
    end
    assert_nil @root.next_sibling
    assert_nil @root.prev_sibling
    sum = nodes.find { |node| node.kind_name == "sum" }
    assert_equal %w[start source_file], sum.ancestors.map(&:kind_name)
  end

  def test_a_cursor_visits_the_same_elements_as_the_tree
    cursor = CST::Cursor.new(@root)
    visited = [] #: Array[[Integer, Integer]]
    walk(cursor, visited)

    assert_equal [@root, *@root.descendants].map { |element| [element.kind, element.offset] }, visited
    assert_equal [@root.kind, 0], [cursor.kind, cursor.offset]
    refute cursor.goto_parent
    refute cursor.goto_next_sibling
  end

  def test_source_positions_and_lines
    text = CST::SourceText.new("é = 1\r\n+ 2\nlast", file: "input")

    assert_equal([[1, 1], [1, 2], [2, 1], [2, 3], [3, 1], [3, 5]],
                 [0, 2, 8, 10, 12, 16].map { |offset| text.position(offset) })
    assert_equal(["é = 1".b, "+ 2".b, "last".b], [1, 2, 3].map { |line| text.line_text(line) })
    location = text.location(8..10)
    assert_equal [2, 1, 2, 4, 8, 11, "+ 2"],
                 [location.line, location.column, location.end_line, location.end_column,
                  location.start_byte, location.end_byte, location.source_line]
    assert_raises(ArgumentError) { text.line_text(0) }
    [-1, 17].each { |offset| assert_raises(RangeError) { text.position(offset) } }
    [-1..2, 2..16, 5..2].each { |range| assert_raises(RangeError) { text.location(range) } }
  end

  def test_adjacent_edits_are_joined_in_source_order
    edits = [[4, 1, "E"], [2, 1, "C"], [2, 0, "+"], [3, 1, "D"], [0, 1, "A"], [6, 0, "!"]].map do |start, length, text|
      CST::TextEdit.new(start: start, delete_length: length, insert_text: text)
    end

    joined = CST::TextEdit.normalize(edits).map { |edit| [edit.start, edit.delete_length, edit.insert_text] }
    assert_equal [[0, 1, "A"], [2, 3, "+CDE"], [6, 0, "!"]], joined
    assert_equal "Ab+CDEf!", CST::SourceText.new("abcdef").apply(edits).text
    [[-1, 0], [0, -1]].each do |start, length|
      assert_raises(ArgumentError) { CST::TextEdit.new(start: start, delete_length: length, insert_text: "") }
    end
  end

  private

  def walk(cursor, visited)
    visited << [cursor.kind, cursor.offset]
    return unless cursor.goto_first_child

    loop do
      walk(cursor, visited)
      break unless cursor.goto_next_sibling
    end
    assert cursor.goto_parent
  end
end
