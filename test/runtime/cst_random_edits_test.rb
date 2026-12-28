# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/runtime/cst"

# Replaces random elements of random trees and compares the result with the text of the elements.
class CSTRandomEditsTest < Minitest::Test
  CST = Ibex::Runtime::CST
  SOURCE = <<~GRAMMAR
    class RandomEditsParser
    pragma cst
    token NUM PLUS LP RP
    lexer
      skip /[[:space:]]+/
      NUM /[0-9]+/
      PLUS '+'
      LP '('
      RP ')'
    end
    rule
    start: list
    list: | list item
    item: NUM opt | LP list RP
    opt: | PLUS NUM
    end
  GRAMMAR

  def test_replacements_and_their_text_edits
    random = Random.new(1)
    60.times do
      root = parse(text(random, 3))
      elements = root.descendants.to_a
      candidates = elements + parse(text(random, 2)).descendants.to_a
      changes = elements.sample(random.rand(1..5), random: random)
                        .to_h { |element| [element, candidates.sample(random: random)] }.compare_by_identity
      editor = CST::SyntaxEditor.new(root)
      changes.each { |element, replacement| editor.replace(element, replacement) }
      edited = editor.apply

      assert_equal source_with(root, changes), edited.to_source
      assert_text_edits(root, edited)
      assert_text_edits(edited, root)
      assert_places(edited)
    end
  end

  def test_lookups_by_offset_find_the_smallest_element
    random = Random.new(2)
    20.times do
      root = parse(" #{text(random, 2)}\n")
      nodes = [root, *root.descendants.grep(CST::SyntaxNode)]
      size = root.to_source.bytesize
      nodes.each do |node|
        (-1..(size + 1)).each do |offset|
          expected = node.tokens.find { |token| token.full_span.cover?(offset) }
          assert expected.equal?(node.token_at(offset)), "token at #{offset}"
        end
      end
      (0..size).to_a.combination(2).each { |from, to| assert_covering(root, from, to) }
      assert_nil root.covering(0..size)
      assert_nil root.covering(2...1)
    end
  end

  private

  def text(random, depth)
    Array.new(random.rand(0..4)) do
      next "( #{text(random, depth - 1)} )" if depth.positive? && random.rand < 0.3

      ["1", "22 ", "1+2", "3 + 44", "\n5"].sample(random: random)
    end.join(" ")
  end

  def source_with(element, changes)
    return changes[element].to_source if changes.key?(element)
    return element.to_source if element.children.empty?

    element.children.map { |child| source_with(child, changes) }.join
  end

  def assert_text_edits(before, after)
    edits = CST::Diff.text_edits(before, after)

    assert_equal after.to_source, before.source_text.apply(edits).text
    refute(edits.any? { |edit| edit.delete_length.zero? && edit.insert_text.empty? })
  end

  def assert_places(root)
    assert_edge_tokens(root)
    root.descendants.each do |element|
      assert_edge_tokens(element) if element.is_a?(CST::SyntaxNode)
      assert_equal element.full_text, root.to_source.byteslice(element.full_span)
      assert_equal element.span, element.location.start_byte...element.location.end_byte
    end
  end

  def assert_covering(root, from, to)
    holders = [root, *root.descendants].select do |element|
      element.full_span.begin <= from && element.full_span.end >= to
    end

    assert_same holders.last, root.covering(from...to)
    assert_same holders.last, root.covering(from..(to - 1))
  end

  def assert_edge_tokens(node)
    assert_equal [node.tokens.first, node.tokens.last].map(&:object_id),
                 [node.first_token, node.last_token].map(&:object_id)
  end

  def parse(source) = parser_class.new.parse_with_syntax(source).syntax_root

  def parser_class
    @parser_class ||= begin
      ast = Ibex::Frontend::Parser.new(SOURCE, file: "edits.y").parse
      automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
      namespace = Module.new
      namespace.module_eval(Ibex::Codegen::Ruby.new(automaton).generate, "edits_parser.rb")
      namespace.const_get(:RandomEditsParser)
    end
  end
end
