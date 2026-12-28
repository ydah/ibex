# frozen_string_literal: true

require_relative "test_helper"

# Lists the short sentences of small grammars without a parser and checks that Equiv comes to the same result.
class EquivLanguageTest < Minitest::Test
  LENGTH = 4
  TOKENS = %w[A B].freeze
  SENTENCES = (0..LENGTH).flat_map { |length| TOKENS.repeated_permutation(length).to_a }.freeze
  LIMITS = { sample_count: 5, max_tokens: LENGTH }.freeze

  def test_results_agree_with_the_languages
    pairs = grammars.first(40).combination(2).to_a
    verdicts = pairs.map do |(left, left_language), (right, right_language)|
      difference = (left_language | right_language) - (left_language & right_language)
      report = compare(left, right)
      if difference.empty?
        assert_equal "no_difference_within_bounds", report.fetch(:result)
      else
        witness = report.fetch(:witness)
        assert_includes difference, witness
        accepted = [left_language, right_language].map { |language| language.include?(witness) ? :accepted : :error }
        assert_equal accepted, report.fetch(:outcomes).values_at(:left, :right)
      end
      difference.empty?
    end
    assert_equal [false, true], verdicts.uniq.sort_by(&:to_s), "both results occur"
  end

  def test_the_machine_accepts_the_language
    grammars.first(40).each do |automaton, language|
      machine = Ibex::Equiv::Machine.new(automaton, entry: "s", max_actions: 100, max_stack: 100)
      accepted = SENTENCES.select { |tokens| machine.finish(machine.run(tokens)).status == :accepted }

      assert_equal language.sort, accepted.sort
      rejected = machine.push(machine.start, "UNKNOWN")
      assert_equal :error, rejected.status
      assert_same rejected, machine.push(rejected, "A")
      assert_same rejected, machine.finish(rejected)
    end
  end

  def test_the_machine_stops_after_its_limits
    # Reading A A B takes three shifts, three reductions and the final accept, with four states on the stack.
    automaton = build("s: A s | B")
    exact = { max_actions: 7, max_stack: 4 }
    result = finish(automaton, **exact)
    assert_equal [:accepted, 7, [1, 0, 0]], [result.status, result.actions, result.reductions]
    errors = { max_actions: 6, max_stack: 3 }.map do |name, limit|
      assert_raises(Ibex::Equiv::Machine::BudgetExceeded) { finish(automaton, **exact, name => limit) }.message
    end
    assert_equal ["(equiv):1:1: simulation exceeded 6 actions",
                  "(equiv):1:1: simulation exceeded stack depth 3"], errors
  end

  def test_arguments
    automaton = build("s: A")
    %i[sample_count max_tokens max_configurations max_actions max_stack].each do |name|
      error = assert_raises(ArgumentError) { Ibex::Equiv.new(automaton, automaton, name => 0) }
      assert_equal "#{name} must be positive", error.message
    end
    { { "x" => "s" } => "unknown left rules: x", { "s" => "y" } => "unknown right rules: y" }.each do |map, message|
      error = assert_raises(ArgumentError) { Ibex::Equiv.new(automaton, automaton, rule_map: map) }
      assert_equal message, error.message
    end
  end

  private

  def compare(left, right)
    Ibex::Equiv.new(left, right, **LIMITS).run
  rescue Ibex::Equiv::Difference => e
    e.details
  end

  def finish(automaton, **limits)
    machine = Ibex::Equiv::Machine.new(automaton, entry: "s", **limits)
    machine.finish(machine.run(%w[A A B]))
  end

  # Grammars without conflicts, each with the sentences up to LENGTH that it derives.
  def grammars
    @grammars ||= begin
      random = Random.new(7)
      Enumerator.produce { %w[s t u].to_h { |name| [name, alternatives(random)] } }.lazy.filter_map do |rules|
        sentences = languages(rules)
        next if sentences.value?([])

        lines = rules.map { |name, list| "#{name}: #{list.map { |items| items.join(' ') }.join(' | ')}" }
        automaton = build(lines.join("\n"))
        [automaton, sentences.fetch("s")] if automaton.conflict_summary.values_at(:sr, :rr) == [0, 0]
      end
    end
  end

  def alternatives(random)
    Array.new(random.rand(1..3)) { Array.new(random.rand(0..3)) { %w[A B A B t u s].sample(random: random) } }.uniq
  end

  def languages(rules)
    sets = Hash.new { |_hash, token| [[token]] }.merge(rules.transform_values { [] })
    loop do
      grown = rules.to_h { |name, list| [name, list.flat_map { |items| sequences(items, sets) }.uniq] }
      return grown if grown.all? { |name, sentences| sentences.length == sets[name].length }

      sets.merge!(grown)
    end
  end

  def sequences(items, sets)
    items.reduce([[]]) do |prefixes, item|
      prefixes.product(sets[item]).map { |prefix, rest| prefix + rest }.select { |tokens| tokens.length <= LENGTH }.uniq
    end
  end

  def build(rules)
    ast = Ibex::Frontend::Parser.new("class P\ntoken A B\nrule\n#{rules}\nend\n", file: "g.y").parse
    Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
  end
end
