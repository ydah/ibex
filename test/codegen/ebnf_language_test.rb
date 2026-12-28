# frozen_string_literal: true

require_relative "../test_helper"

# A generated parser accepts exactly the inputs that the same expression accepts as a regular expression.
class EbnfLanguageTest < Minitest::Test
  EXPRESSIONS = {
    "A?" => /A?/, "A*" => /A*/, "A+" => /A+/, "(A B)* C?" => /(AB)*C?/, "(A | B C)+" => /(A|BC)+/,
    "(A B?)*" => /(AB?)*/,
    "separated_list(A, B)" => /(A(BA)*)?/, "separated_nonempty_list(A, B)" => /A(BA)*/,
    "separated_list(A, B) C" => /(A(BA)*)?C/,
    "separated_list(separated_nonempty_list(A, B), C)" => /(A(BA)*(CA(BA)*)*)?/,
    "separated_list((A B), C?)" => /(AB(C?AB)*)?/, "pair(A, separated_list(B, C))" => /A(B(CB)*)?A/
  }.freeze
  INPUTS = (0..6).flat_map { |length| %w[A B C].repeated_permutation(length).map(&:join) }.freeze

  def test_accepts_the_same_inputs_as_a_regular_expression
    EXPRESSIONS.each do |expression, pattern|
      parser_class = build(expression)
      expected = INPUTS.grep(/\A(?:#{pattern})\z/)

      refute_empty expected
      assert_equal expected, INPUTS.select { |input| accepts?(parser_class, input) }, expression
    end
  end

  private

  def accepts?(parser_class, input)
    tokens = input.chars.map { |name| [name.to_sym, name] }
    parser = parser_class.new
    parser.define_singleton_method(:next_token) { tokens.shift || [false, nil] }
    parser.do_parse
    true
  rescue Ibex::Runtime::ParseError
    false
  end

  def build(expression)
    source = "class Ebnf\npragma extended\ntoken A B C\nstart s\nrule\npair(X, Y): X Y X\ns: #{expression}\nend\n"
    ast = Ibex::Frontend::Parser.new(source, file: "ebnf.y", mode: :extended).parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast, mode: :extended).normalize).build
    assert_empty automaton.states.flat_map(&:conflicts), expression
    namespace = Module.new
    namespace.module_eval(Ibex::Codegen::Ruby.new(automaton).generate, "ebnf.rb", 1)
    namespace.const_get(:Ebnf)
  end
end
