# frozen_string_literal: true

require_relative "../test_helper"

# Random grammars return the same values and locations with and without `%inline`.
class InlineValuesTest < Minitest::Test
  NAMES = %w[s x y z w].freeze
  TOKENS = %w[A B C].freeze
  SENTENCES = (0..4).flat_map { |length| TOKENS.repeated_permutation(length).to_a }.freeze
  # An empty phrase at the end of `x` is not part of the next token.
  EMPTY_END = <<~RULES
    s: x B { result = [val, @1.to_h] }
    x: C z
    %inline z: %empty
  RULES

  def test_inlining_does_not_change_the_result
    random = Random.new(3)
    compared = Array.new(200) { compare(random_rules(random)) }.compact

    assert_operator compared.length, :>, 80
    assert_operator compared.sum, :>, 100
    assert_equal 1, compare(EMPTY_END)
  end

  # Within one expanded rule, `_values` also has the values of the inline parts before the action.
  def test_inlining_a_whole_rule_keeps_the_values_around_each_action
    random = Random.new(4)
    compared = Array.new(150) do
      rules = random_rules(random, %w[s z w])
      compare(rules.gsub("result = [", "result = [_values, "))
    end.compact

    assert_operator compared.length, :>, 80
    assert_operator compared.sum, :>, 100
  end

  private

  # Returns the number of accepted sentences, or nil for a grammar with conflicts.
  def compare(rules)
    plain, inlined = [rules.gsub("%inline ", ""), rules].map { |source| parser(source) }
    return unless plain && inlined

    SENTENCES.count do |sentence|
      expected = parse(plain, sentence)
      assert_equal expected, parse(inlined, sentence), "#{rules}#{sentence.join(' ')}"
      expected != :rejected
    end
  end

  def random_rules(random, names = NAMES)
    inlined = names == NAMES ? names.last(3).select { random.rand < 0.6 } : names.drop(1)
    number = 0
    names.each_with_index.map do |name, index|
      callees = names.drop(index + 1) + (names == NAMES && index < 2 ? [name] : [])
      alternatives = Array.new(random.rand(1..3)) do
        Array.new(random.rand(0..3)) do
          (random.rand < 0.5 || callees.empty? ? TOKENS : callees).sample(random: random)
        end
      end
      bodies = alternatives.uniq.map { |items| alternative(items, number += 1) }
      "#{'%inline ' if inlined.include?(name)}#{name}: #{bodies.join("\n  | ")}\n"
    end.join
  end

  def alternative(items, number)
    return "%empty { result = [#{number}, val, @$.to_h] }" if items.empty?

    middle = number.modulo(5).zero? && items.length > 1 ? ["{ result = [:middle, val[0]] }"] : []
    action = case number % 3
             when 0 then ""
             when 1 then "{ result = [#{number}, *val, @$.to_h] }"
             else "{ result = [#{number}, val.length, val[-1], @1.to_h, @#{items.length}.to_h] }"
             end
    [items.first, *middle, *items.drop(1), action].join(" ")
  end

  def parser(rules)
    source = "class InlineValues\ntoken A B C\nrule\n#{rules}end\n"
    ast = Ibex::Frontend::Parser.new(source, file: "inline.y", mode: :extended).parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast, mode: :extended).normalize, algorithm: :lr1).build
    return if automaton.states.any? { |state| state.conflicts.any? }

    namespace = Module.new
    namespace.module_eval(Ibex::Codegen::Ruby.new(automaton).generate, "inline.rb", 1)
    namespace.const_get(:InlineValues)
  end

  def parse(parser_class, sentence)
    tokens = sentence.each_with_index.map do |name, index|
      [name.to_sym, "#{name}#{index}", place(index)]
    end
    tokens << [false, nil, place(sentence.length)]
    parser = parser_class.new
    parser.define_singleton_method(:next_token) { tokens.shift }
    parser.do_parse
  rescue Ibex::Runtime::ParseError
    :rejected
  end

  def place(index) = { line: 1, column: (index * 3) + 1, end_line: 1, end_column: (index * 3) + 3 }
end
