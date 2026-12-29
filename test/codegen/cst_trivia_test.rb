# frozen_string_literal: true

require_relative "../test_helper"

# Checks the kind of each skipped text and the token that keeps it.
class CSTTriviaTest < Minitest::Test
  GRAMMAR = <<~'IBEX'
    class TriviaParser
    pragma cst
    token NUM
    lexer
      skip /[ \t]+/
      skip /\r?\n/
      skip /(?:#|\/\/)[^\n]*/
      skip /\/\*.*?\*\//m
      skip /~/
      NUM /[0-9]+/
    end
    rule
    s: NUM NUM
    end
  IBEX
  SOURCE = " 1 # a\n\r\n// b\n/* c */~2 /* d */"
  # The text between the tokens is divided after the first line break.
  LINE = [["whitespace", " "], ["line_comment", "# a"], %W[newline \n]].freeze
  NEXT_LINES = [%W[newline \r\n], ["line_comment", "// b"], %W[newline \n], ["block_comment", "/* c */"],
                ["custom_skip", "~"]].freeze
  FIRST = [["whitespace", " "]].freeze
  LAST = [["whitespace", " "], ["block_comment", "/* d */"]].freeze

  def test_each_token_keeps_its_trivia
    expected = {
      leading: [[FIRST, []], [LINE + NEXT_LINES, []], [LAST, []]],
      balanced: [[FIRST, LINE], [NEXT_LINES, LAST], [[], []]],
      drop: [[[], []], [[], []], [[], []]]
    }
    expected.each do |policy, tokens|
      tree = build(policy).new.parse_with_syntax(SOURCE).syntax_root
      assert_equal tokens, tree.tokens.map { |token| trivia(tree, token) }, policy
      assert_equal policy == :drop ? "12" : SOURCE, tree.to_source
    end
  end

  def test_the_span_of_a_token_covers_its_text
    %i[leading balanced].each do |policy|
      build(policy).new.parse_with_syntax(SOURCE).syntax_root.tokens.each do |token|
        assert_equal [token.text, token.full_text],
                     [token.span, token.full_span].map { |span| SOURCE.byteslice(span) }, policy
      end
    end
  end

  def test_each_kind_belongs_to_one_group
    tree = build(:leading).new.parse_with_syntax(SOURCE).syntax_root
    kinds = tree.kinds
    groups = %i[terminal? nonterminal? trivia? error?].to_h do |group|
      [group, (0...kinds.to_h.fetch(:names).length).select { |kind| kinds.public_send(group, kind) }
                                                   .map { |kind| kinds.name(kind) }]
    end

    assert_equal %w[$eof error NUM], groups.fetch(:terminal?)
    assert_equal %w[s], groups.fetch(:nonterminal?)
    assert_equal %w[error_node lexical_error_token], groups.fetch(:error?).sort
    assert_empty(groups.values.combination(2).flat_map { |left, right| left & right })
    assert_includes groups.fetch(:trivia?), "whitespace"
  end

  private

  def trivia(tree, token)
    [token.green.leading, token.green.trailing].map do |items|
      items.map { |item| [tree.kinds.name(item.kind), item.text] }
    end
  end

  def build(policy)
    ast = Ibex::Frontend::Parser.new(GRAMMAR, file: "trivia.y").parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
    namespace = Module.new
    namespace.module_eval(Ibex::Codegen::Ruby.new(automaton, cst_trivia: policy).generate, "trivia.rb", 1)
    namespace.const_get(:TriviaParser)
  end
end
