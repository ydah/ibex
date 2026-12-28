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
        assert_equal accepted.first == :accepted ? "left_only" : "right_only", report.fetch(:direction)
      end
      report[:method]
    end
    # A sample of one grammar can only be a sentence that the other one rejects.
    assert_equal [nil, "left_to_right_sampling", "right_to_left_sampling"], verdicts.uniq.sort_by(&:to_s)
  end

  def test_a_rule_map_compares_the_derivations
    maps = %w[s t u].to_h { |name| [name, name] }
    verdicts = grammars.first(40).combination(2).map do |(left, _, left_traces), (right, _, right_traces)|
      report = compare(left, right, rule_map: maps)
      if left_traces == right_traces
        assert_equal "no_difference_within_bounds", report.fetch(:result)
      else
        witness = report.fetch(:witness)
        refute_equal left_traces[witness], right_traces[witness], witness.inspect
        both = left_traces.key?(witness) && right_traces.key?(witness)
        assert_equal both ? "tree" : "language", report.fetch(:difference_kind)
      end
      report.fetch(:difference_kind, "none")
    end
    assert_equal %w[language none tree], verdicts.uniq.sort, "all results occur"
  end

  def test_a_rule_map_follows_renamed_and_reordered_rules
    names = { "s" => "x", "t" => "y", "u" => "s", "A" => "A", "B" => "B" }
    grammars.first(40).each do |automaton, _, _, rules|
      renamed = rules.to_h { |name, list| [names.fetch(name), list.map { |items| names.values_at(*items) }] }
      other = build(renamed.sort.reverse, start: "x")
      map = names.slice(*rules.keys)
      report = compare(automaton, other, rule_map: map)
      assert_equal ["no_difference_within_bounds", map], report.values_at(:result, :rule_map), rules.inspect
    end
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

  def test_a_context_is_completed_to_the_shortest_sentence
    starts = (0..2).flat_map { |length| TOKENS.repeated_permutation(length).to_a }
    grammars.first(40).each do |automaton, language|
      machine = Ibex::Equiv::Machine.new(automaton, entry: "s", max_actions: 100, max_stack: 100)
      witness = Ibex::Equiv::ContextWitness.new(automaton.grammar, [[automaton, machine]])
      starts.product([*TOKENS, "$eof"]).each do |symbols, terminal|
        difference = Ibex::Verify::ContextComparison::Difference.new(entry: "s", symbols: symbols, terminal: terminal,
                                                                     states: [], actions: [])
        found = witness.candidates(difference).first
        next assert_equal(symbols, found) if terminal == "$eof"

        prefix = [*symbols, terminal]
        shortest = language.select { |tokens| tokens.first(prefix.length) == prefix }.map(&:length).min
        next assert_operator(found&.length || LENGTH.succ, :>, LENGTH) unless shortest

        assert_equal shortest, found&.length, prefix.inspect
        assert_includes language, found
      end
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

  def compare(left, right, **options)
    Ibex::Equiv.new(left, right, **LIMITS, **options).run
  rescue Ibex::Equiv::Difference => e
    e.details
  end

  def finish(automaton, **limits)
    machine = Ibex::Equiv::Machine.new(automaton, entry: "s", **limits)
    machine.finish(machine.run(%w[A A B]))
  end

  # Grammars without conflicts, each with the sentences up to LENGTH that it derives, and their only derivations.
  def grammars
    @grammars ||= begin
      random = Random.new(7)
      Enumerator.produce { %w[s t u].to_h { |name| [name, alternatives(random)] } }.lazy.filter_map do |rules|
        derivations = languages(rules)
        next if derivations.value?({})

        automaton = build(rules)
        traces = derivations.fetch("s")
        [automaton, traces.keys, traces, rules] if automaton.conflict_summary.values_at(:sr, :rr) == [0, 0]
      end
    end
  end

  def alternatives(random)
    Array.new(random.rand(1..3)) { Array.new(random.rand(0..3)) { %w[A B A B t u s].sample(random: random) } }.uniq
  end

  # The sentences of each rule with the reductions, in their order, that read them.
  def languages(rules)
    sets = Hash.new { |_hash, token| { [token] => [] } }.merge(rules.transform_values { {} })
    loop do
      grown = rules.to_h do |name, list|
        traces = list.flat_map do |items|
          sequences(items, sets).map { |tokens, trace| [tokens, trace + [[name, items]]] }
        end
        [name, traces.uniq(&:first).to_h]
      end
      return grown if grown.all? { |name, traces| traces.length == sets[name].length }

      sets.merge!(grown)
    end
  end

  def sequences(items, sets)
    items.reduce([[[], []]]) do |prefixes, item|
      joined = prefixes.product(sets[item].to_a).map { |(tokens, trace), (more, rest)| [tokens + more, trace + rest] }
      joined.select { |tokens, _trace| tokens.length <= LENGTH }.uniq(&:first)
    end
  end

  def build(rules, start: "s")
    rules = rules.map { |name, list| "#{name}: #{list.map { |items| items.join(' ') }.join(' | ')}\n" } unless
      rules.is_a?(String)
    source = "class P\ntoken A B\nstart #{start}\nrule\n#{Array(rules).join}\nend\n"
    ast = Ibex::Frontend::Parser.new(source, file: "g.y").parse
    Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
  end
end
