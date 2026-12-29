# frozen_string_literal: true

require_relative "../test_helper"

class ConflictSearchEntriesTest < Minitest::Test
  # States merge the contexts of both entries, and only the second one is ambiguous.
  RULES = "s: A y B | A z D\nt: y | z\ny: C\nz: C\n"

  def test_an_ambiguity_of_a_later_start_symbol_is_found
    [%w[s t], %w[t s]].each do |starts|
      automaton = build(RULES, starts)
      example = Ibex::LALR::Counterexample.new(automaton).all.fetch(0)

      assert_equal [%w[s t], true, ["C"]],
                   [automaton.grammar.starts.sort, example.fetch(:unifying), example.fetch(:sentence)]
      assert_equal ["C"], ambiguity(automaton).fetch(:conflicts).fetch(0).fetch(:sentence)
    end
  end

  def test_several_start_symbols_are_as_ambiguous_as_each_of_them
    random = Random.new(7)
    results = Array.new(150) do
      rules = random_rules(random)
      together, *alone = [%w[s t], %w[s], %w[t]].map { |starts| result(build(rules, starts)) }
      next if [together, *alone].include?("inconclusive")

      assert_equal alone.include?("ambiguous"), together == "ambiguous", rules
      [together, alone]
    end.compact

    assert_operator results.count { |together, _| together == "ambiguous" }, :>, 20
    assert_operator results.count { |together, _| together != "ambiguous" }, :>, 20
    assert_operator results.count { |_, alone| alone.uniq.length == 2 }, :>, 5
  end

  private

  def random_rules(random)
    %w[s t u v].each_with_index.map do |name, index|
      choices = [%w[A B], %w[s t u v].drop(index + 1)].reject(&:empty?)
      bodies = Array.new(random.rand(1..3)) do
        Array.new(random.rand(1..3)) { choices.sample(random: random).sample(random: random) }.join(" ")
      end
      "#{name}: #{bodies.uniq.join(' | ')}\n"
    end.join
  end

  def build(rules, starts)
    source = "class P\npragma extended\ntoken A B C D\nstart #{starts.join(' ')}\nrule\n#{rules}end\n"
    grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "p.y").parse, mode: :extended).normalize
    Ibex::LALR::Builder.new(grammar).build
  end

  def ambiguity(automaton) = Ibex::Codegen::Ambiguity.new(automaton, max_tokens: 14, max_configurations: 20_000).to_h

  def result(automaton) = ambiguity(automaton).fetch(:status)
end
