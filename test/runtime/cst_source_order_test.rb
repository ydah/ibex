# frozen_string_literal: true

require_relative "../test_helper"

class CSTSourceOrderTest < Minitest::Test
  # rules, input, parser options
  CASES = {
    "trivia after an empty right edge" => ["s: A q\nq: r\nr: %empty", "a  #c\n"],
    "trivia before an empty right edge and a token" => ["s: B p C\np: A r\nr: %empty", "b a  c"],
    "trivia before a discarded token" => ["s: B\n | error C", "b  a  c"],
    "discard after a reduced error" => ["s: e C\ne: x B f\nx: error\nf: error", "a b a a  c"],
    "discard before a lexical error" => ["s: e C\ne: error", "a  b  ?"],
    "inserted token" => ["s: A B C", "a  c", { repair: 1 }],
    "deletion after buffered tokens" => ["s: B A B", "b a a a b", { repair: 1 }],
    "lexical error while repair reads ahead" => ["s: A", "a\nb  c?", { repair: 1 }],
    "stack limit at a token" => ["s: A s\n | %empty", "a  a  a  ", { depth: 3 }]
  }.freeze

  def test_syntax_trees_keep_consumed_source_in_order
    CASES.each do |name, (rules, input, options)|
      %i[leading balanced].each do |policy|
        actual = parse(rules, input, policy, options || {}).syntax_root.to_source

        assert_equal options&.key?(:depth) ? input.byteslice(0, actual.bytesize) : input, actual, "#{name} (#{policy})"
        refute_empty actual
      end
    end
  end

  def test_inserted_tokens_do_not_take_trivia
    result = parse("s: A B C", "a  c", :balanced, { repair: 1 })
    missing = result.syntax_root.tokens.find(&:missing?)

    assert_equal 0, missing.green.full_width
  end

  private

  def parse(rules, input, policy, options)
    source = <<~GRAMMAR
      class P
      pragma extended
      pragma cst
      token A B C
      lexer
        skip /[ \\n]+/
        skip /#[^\\n]*/
        A 'a'
        B 'b'
        C 'c'
      end
      rule
      #{rules}
      end
    GRAMMAR
    ast = Ibex::Frontend::Parser.new(source, file: "source-order.y", mode: :extended).parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast, mode: :extended).normalize).build
    namespace = Module.new
    namespace.module_eval(Ibex::Codegen::Ruby.new(automaton, cst_trivia: policy).generate, "source_order.rb")
    parser = namespace.const_get(:P).new
    parser.repair_policy = Ibex::Runtime::RepairPolicy.new(success_shifts: options[:repair]) if options[:repair]
    parser.resource_limits = Ibex::Runtime::ResourceLimits.new(max_stack_depth: options[:depth]) if options[:depth]
    parser.parse_with_syntax(input)
  end
end
