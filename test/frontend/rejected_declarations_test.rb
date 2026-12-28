# frozen_string_literal: true

require_relative "../test_helper"

class RejectedDeclarationsTest < Minitest::Test
  def test_start_and_recovery_declarations_that_repeat_a_name
    {
      "start s\nstart s" => "3:1: duplicate start declaration",
      "start s s" => "2:1: start symbols must be unique",
      "%recover sync: A\n%recover sync: A" => "3:1: duplicate %recover declaration",
      "%recover sync: A A" => "2:1: %recover sync tokens must be unique",
      "%recover sync: UNKNOWN" => "2:1: %recover sync references nonterminal or missing token UNKNOWN"
    }.each { |declaration, message| assert_rejected(message, "class P\n#{declaration}\nrule\ns: A\nend\n") }
  end

  def test_lexer_declarations_without_usable_rules_or_states
    state = "  state %s do\n    A /a/\n  end\n"
    {
      "" => "3:1: lexer declaration requires at least one rule",
      "  A \"\"\n" => "4:3: lexer pattern must not be empty",
      format(state, "INITIAL") => "4:3: lexer state INITIAL is reserved",
      format(state, "TEXT") * 2 => "7:3: duplicate lexer state TEXT"
    }.each do |rules, message|
      assert_rejected(message, "class P\ntoken A\nlexer\n#{rules}end\nrule\ns: A\nend\n")
    end
    lexer = "lexer\n  A /a/\nend\n"
    assert_rejected("6:1: duplicate lexer declaration", "class P\ntoken A\n#{lexer}#{lexer}rule\ns: A\nend\n")
  end

  def test_node_annotations_with_names_that_ruby_cannot_use
    {
      "node(a, b)" => '@node name "node" must be a Ruby constant identifier',
      "Node(a, a)" => '@node field "a" is duplicated',
      "Node(a, B)" => '@node field "B" must be a Ruby local identifier',
      "Node(a, class)" => '@node field "class" must be a Ruby local identifier'
    }.each { |node, message| assert_rejected("3:8: #{message}", "class P\nrule\ns: A B @node #{node}\nend\n") }
  end

  private

  def assert_rejected(message, source)
    error = assert_raises(Ibex::Error, source) do
      ast = Ibex::Frontend::Parser.new(source, file: "grammar.y", mode: :extended).parse
      Ibex::Normalizer.new(ast, mode: :extended).normalize
    end
    assert_equal "grammar.y:#{message}", error.message
  end
end
