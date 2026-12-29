# frozen_string_literal: true

require_relative "../test_helper"

# The canonical LR(1) parser shows where a conflict of a merged state really occurs.
class ConflictPathsTest < Minitest::Test
  def test_paths_are_the_shortest_on_which_the_conflict_occurs
    random = Random.new(3)
    found = Array.new(400) do |index|
      grammar = random_grammar(random)
      automaton = Ibex::LALR::Builder.new(grammar, algorithm: index.even? ? :lalr : :slr).build
      canonical = Ibex::LALR::Builder.new(grammar, algorithm: :lr1).build
      paths = Ibex::LALR::ConflictPaths.new(automaton, max_nodes: 100_000)
      each_conflict(automaton) do |name, state, conflict|
        path = paths.find(automaton.entry_states.fetch(name), state.id, conflict)
        reference = shortest_length(automaton, canonical, name, state, conflict)

        reference ? assert_equal(reference, path&.length, @source) : assert_nil(path)
        assert_path(automaton, canonical, name, state, conflict, path) if path
        path&.length
      end
    end.flatten(1)

    assert_operator found.count(nil), :>, 20
    assert_operator found.compact.max, :>, 4
    assert_operator found.compact.length, :>, 300
  end

  # The first entry of a conflict can be one that only merged states connect to it.
  def test_examples_start_at_an_entry_on_which_the_conflict_occurs
    random = Random.new(4)
    later = Array.new(300) do
      automaton = Ibex::LALR::Builder.new(random_grammar(random)).build
      canonical = Ibex::LALR::Builder.new(automaton.grammar, algorithm: :lr1).build
      examples = Ibex::LALR::Counterexample.new(automaton, max_tokens: 1, max_configurations: 2_000).all
      conflicts = automaton.states.flat_map { |state| state.conflicts.map { |conflict| [state, conflict] } }
      conflicts.zip(examples).map do |(state, conflict), example|
        assert_example(automaton, canonical, state, conflict, example) unless example[:unifying]
      end
    end

    assert_operator later.flatten.count(true), :>, 5
  end

  private

  # Returns whether only an entry after the first one has the conflict.
  def assert_example(automaton, canonical, state, conflict, example)
    lengths = conflict[:entries].to_h { |name| [name, shortest_length(automaton, canonical, name, state, conflict)] }
    entry, length = lengths.find { |_name, value| value }
    return unless entry

    path = example[:symbol_path].map { |name| automaton.grammar.symbol(name).id }
    assert_equal length, path.length, @source
    assert_path(automaton, canonical, entry, state, conflict, path)
    entry != lengths.keys.first
  end

  def random_grammar(random)
    names = %w[s t u v]
    rules = names.each_with_index.map do |name, index|
      choices = [%w[A B C], names.drop([index - 1, 0].max)]
      bodies = Array.new(random.rand(1..3)) do
        Array.new(random.rand(0..3)) { choices.sample(random: random).sample(random: random) }.join(" ")
      end
      "#{name}: #{bodies.uniq.join(' | ')}\n"
    end
    @source = "class P\npragma extended\ntoken A B C\nstart s t\nrule\n#{rules.join}end\n"
    Ibex::Normalizer.new(Ibex::Frontend::Parser.new(@source, file: "paths.y").parse, mode: :extended).normalize
  end

  def each_conflict(automaton)
    automaton.grammar.starts.flat_map do |name|
      automaton.states.flat_map do |state|
        state.conflicts.map { |conflict| yield name, state, conflict }
      end
    end
  end

  # A breadth-first walk through both parsers at once.
  def shortest_length(automaton, canonical, name, state, conflict)
    level = [[canonical, automaton].map { |table| table.entry_states.fetch(name) }]
    seen = level.dup
    length = 0
    until level.empty?
      return length if level.any? { |exact, merged| merged == state.id && occurs?(canonical, exact, conflict) }

      level = level.flat_map { |exact, merged| successors(canonical, automaton, exact, merged) }.uniq - seen
      seen.concat(level)
      length += 1
    end
  end

  def successors(canonical, automaton, exact, merged)
    canonical.states[exact].transitions.map do |symbol, target|
      [target, automaton.states[merged].transitions.fetch(symbol)]
    end
  end

  def assert_path(automaton, canonical, name, state, conflict, path)
    ends = [automaton, canonical].map do |table|
      path.inject(table.entry_states.fetch(name)) { |id, symbol| table.states[id].transitions.fetch(symbol) }
    end
    assert_equal state.id, ends.first
    assert occurs?(canonical, ends.last, conflict)
  end

  # Whether the token can follow the reductions of the conflict in this canonical state.
  def occurs?(canonical, state, conflict)
    grammar = canonical.grammar
    token = grammar.symbol(conflict[:symbol]).id
    complete = canonical.states[state].items.select do |item|
      item.production >= 0 && item.dot == grammar.productions[item.production].rhs.length &&
        item.lookaheads.include?(token)
    end.map(&:production)
    return complete.include?(conflict[:reduce]) if conflict[:type] == :shift_reduce

    (complete & conflict[:reductions]).length > 1
  end
end
