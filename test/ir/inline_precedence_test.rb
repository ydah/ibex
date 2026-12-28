# frozen_string_literal: true

require_relative "../test_helper"

# Random grammars get the same parser table when the inline rules are written out by hand.
class InlinePrecedenceTest < Minitest::Test
  TOKENS = %w[A B C D].freeze
  LEVELS = "prechigh\n  left A\n  right B\n  nonassoc C\n  left HIGH\npreclow\n"

  def test_the_precedence_of_expanded_rules
    random = Random.new(11)
    decided = Array.new(400) do
      rules = random_rules(random)
      inlined, written = [source(rules), source(written_out(rules))].map { |text| table(text) }

      assert_equal written, inlined, source(rules)
      inlined.last
    end

    assert_operator decided.count(true), :>, 100
  end

  private

  # An alternative is a list of names and the symbol of its `= NAME`.
  def random_rules(random)
    callees = { "e" => %w[p q f], "p" => %w[q f], "q" => %w[f], "f" => TOKENS }
    callees.to_h do |name, names|
      alternatives = Array.new(2) do
        items = Array.new(random.rand(1..3)) { (random.rand < 0.5 ? TOKENS : names).sample(random: random) }
        items = ["e", *items, "e"] if name == "e"
        [items, random.rand < 0.3 ? %w[A B HIGH].sample(random: random) : nil]
      end
      [name, name == "e" ? [*alternatives, [%w[D], nil]] : alternatives]
    end
  end

  def written_out(rules)
    rules.slice("e", "f").transform_values do |alternatives|
      alternatives.flat_map { |alternative| expand(alternative, rules) }
    end
  end

  # The last token or inner `= NAME` gives the precedence, as in a rule without inline parts.
  def expand((items, explicit), rules)
    results = items.inject([[[], nil]]) do |prefixes, item|
      choices = if %w[p q].include?(item)
                  rules.fetch(item).flat_map { |alternative| expand(alternative, rules) }
                else
                  [[[item], TOKENS.include?(item) ? item : nil]]
                end
      prefixes.product(choices).map { |(left, before), (right, after)| [left + right, after || before] }
    end
    results.map { |symbols, precedence| [symbols, explicit || precedence] }
  end

  def source(rules)
    text = rules.map do |name, alternatives|
      bodies = alternatives.map { |items, explicit| [*items, *("= #{explicit}" if explicit)].join(" ") }
      "#{'%inline ' if %w[p q].include?(name)}#{name}: #{bodies.join("\n  | ")}\n"
    end
    "class P\ntoken #{TOKENS.join(' ')}\n#{LEVELS}rule\n#{text.join}end\n"
  end

  def table(text)
    ast = Ibex::Frontend::Parser.new(text, file: "inline.y", mode: :extended).parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast, mode: :extended).normalize).build
    states = automaton.states
    decided = states.flat_map(&:conflicts).any? { |conflict| conflict.dig(:resolution, :by) == :precedence }
    [states.map(&:actions), states.map(&:gotos), automaton.conflict_summary, decided]
  end
end
