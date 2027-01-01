# frozen_string_literal: true

require_relative "../test_helper"
require "pp"
require "ibex/runtime/cst"

class CSTRedTest < Minitest::Test
  def test_children_are_lazy_memoized_and_offsets_are_contiguous
    root = syntax_root
    assert(root.instance_variable_get(:@children).all?(&:nil?))
    expression = root.child_at(0)

    assert_same expression, root.child_at(0)
    assert_equal 1, root.instance_variable_get(:@children).compact.length
    assert_instance_of Ibex::Runtime::CST::SyntaxNode, expression
    assert_equal [0, 2, 3], expression.children.map(&:offset)
    assert_equal [0...2, 2...3, 3...5], expression.children.map(&:full_span)
    assert_equal " 1+ 2\n".b, root.to_source
  end

  def test_structural_equality_is_distinct_from_occurrence_identity
    root = repeated_syntax_root
    first, second = root.child_at(0).children

    assert_same first.green, second.green
    assert_equal first, second
    refute first.same_node?(second)
    assert first.same_node?(root.child_at(0).child_at(0))
  end

  def test_every_occurrence_is_the_same_node_only_as_itself
    green = ->(children) { Ibex::Runtime::CST::GreenNode.new(kind: 4, children: children) }
    empty = green.call([])
    pair = green.call([empty, empty, green_token(2, "")])
    root = Ibex::Runtime::CST::SyntaxNode.new(green: green.call([pair, pair, empty]), kinds: kinds)
    elements = [root, *root.descendants]
    again = [root, *root.descendants]

    assert_equal 10, elements.length
    elements.each_with_index do |element, index|
      assert_equal([index], again.each_index.select { |other| element.same_node?(again.fetch(other)) })
    end
  end

  def test_spans_locations_and_trivia_ownership_use_byte_offsets
    root = syntax_root
    first = root.first_token
    eof = root.last_token

    assert_equal 0...2, first.full_span
    assert_equal 1...2, first.span
    assert_equal first, root.token_at(0)
    assert_equal eof, root.token_at(5)
    assert_equal [1, 2], root.source_text.position(1)
    assert_equal 1, first.location.line
    assert_equal 2, first.location.column
  end

  def test_navigation_search_errors_and_covering
    root = syntax_root
    expression = root.child_at(0)
    middle = expression.child_at(1)

    assert_equal expression, middle.parent
    assert_equal expression.child_at(0), middle.prev_sibling
    assert_equal expression.child_at(2), middle.next_sibling
    assert_equal expression, root.covering(1...5)
    assert_equal middle, root.covering(2...3)
    assert_equal [middle], root.find(kind: 3).to_a
    assert_empty root.each_error.to_a
  end

  def test_elements_are_found_by_the_name_that_they_show
    root = syntax_root
    root.descendants.each { |element| assert_includes root.find(kind: element.kind_name).to_a, element }

    error = assert_raises(KeyError) { root.find(kind: "unknown") }
    assert_equal "unknown syntax kind: unknown", error.message
  end

  def test_inspect_is_short_and_pretty_print_shows_the_tree
    root = syntax_root
    expression = root.child_at(0)
    token = root.first_token

    assert_equal "#<Ibex::Runtime::CST::SyntaxToken #{token.kind_name} 1...2 \"1\">", token.inspect
    assert_equal "#<Ibex::Runtime::CST::SyntaxNode #{expression.kind_name} 1...5 \"1+ 2\">", expression.inspect
    lines = PP.pp(root, +"").lines(chomp: true)
    assert_equal root.descendants.count + 1, lines.length
    assert_equal [root.kind_name, "  #{expression.kind_name}", "    #{token.kind_name} \"1\""], lines.take(3)
    assert_includes PP.pp({ tree: root }, +""), "#{root.kind_name}\n"
    refute_includes [root].inspect, "@green"
  end

  def test_walk_and_cursor_have_deterministic_enter_leave_order
    root = syntax_root
    events = []
    root.walk { |event, element| events << [event, element.kind] }

    assert_equal(
      [
        [:enter, kind(:source_file)], [:enter, 4],
        [:enter, 2], [:leave, 2], [:enter, 3], [:leave, 3],
        [:enter, 2], [:leave, 2], [:leave, 4],
        [:enter, 0], [:leave, 0], [:leave, kind(:source_file)]
      ],
      events
    )

    cursor = root.cursor
    assert cursor.goto_first_child
    assert_equal 4, cursor.kind
    assert cursor.goto_first_child
    assert_equal 2, cursor.kind
    assert cursor.goto_next_sibling
    assert_equal 3, cursor.kind
    assert cursor.goto_parent
    assert_equal 4, cursor.kind
  end

  def test_drop_policy_rejects_coordinate_apis
    root = syntax_root(trivia_policy: :drop)

    assert_raises(Ibex::Runtime::CST::TriviaDroppedError) { root.span }
    assert_raises(Ibex::Runtime::CST::TriviaDroppedError) { root.token_at(0) }
    assert_equal " 1+ 2\n".b, root.to_source
  end

  private

  def repeated_syntax_root
    shared = green_token(2, "1")
    expression = Ibex::Runtime::CST::GreenNode.new(kind: 4, children: [shared, shared])
    green = Ibex::Runtime::CST::GreenNode.new(
      kind: kind(:source_file),
      children: [expression, green_token(0, "")],
      flags: Ibex::Runtime::CST::Flags::SYNTHETIC
    )
    Ibex::Runtime::CST::SyntaxNode.new(green: green, kinds: kinds)
  end

  def syntax_root(trivia_policy: :leading)
    first = green_token(2, "1", leading: " ")
    plus = green_token(3, "+")
    second = green_token(2, "2", leading: " ")
    expression = Ibex::Runtime::CST::GreenNode.new(kind: 4, children: [first, plus, second])
    eof = green_token(0, "", leading: "\n")
    green = Ibex::Runtime::CST::GreenNode.new(
      kind: kind(:source_file), children: [expression, eof],
      flags: Ibex::Runtime::CST::Flags::SYNTHETIC
    )
    source = Ibex::Runtime::CST::SourceText.new(green.to_source, file: "red.txt")
    Ibex::Runtime::CST::SyntaxNode.new(
      green: green, kinds: kinds, trivia_policy: trivia_policy, source_text: source
    )
  end

  def green_token(token_kind, text, leading: "")
    trivia = if leading.empty?
               []
             else
               [Ibex::Runtime::CST::GreenTrivia.new(kind: kind(:whitespace), text: leading)]
             end
    Ibex::Runtime::CST::GreenToken.new(kind: token_kind, text: text, leading: trivia)
  end

  def kind_metadata
    @kind_metadata ||= begin
      source = <<~GRAMMAR
        class RedParser
        pragma cst
        token NUM PLUS
        rule
        expression: NUM PLUS NUM
        end
      GRAMMAR
      ast = Ibex::Frontend::Parser.new(source, file: "red.y").parse
      grammar = Ibex::Normalizer.new(ast).normalize
      Ibex::Codegen::CSTMetadata.new(grammar).build
    end
  end

  def kinds
    @kinds ||= Ibex::Runtime::CST::Kind.new(kind_metadata.fetch(:kinds))
  end

  def kind(name)
    kinds.fetch(name)
  end
end
