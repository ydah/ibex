# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/codegen/ambiguity"

# Compares conflict examples with the derivation trees that the productions alone allow.
class CounterexampleLanguageTest < Minitest::Test
  TERMINALS = %w[A B].freeze

  # Only the check of a reduction that is not part of the shift/reduce conflict finds `B A A A` twice.
  THREE_ACTIONS = "class ThreeActions\ntoken A B\nrule\ns: y | B x A | y A A\nx: A | A x\ny: B A |\nend\n"

  def test_examples_have_two_trees
    seen = Hash.new(0)
    each_automaton(150) do |automaton|
      Ibex::LALR::Counterexample.new(automaton, max_tokens: 6, max_configurations: 3000).all.each do |example|
        seen[example.fetch(:unifying)] += 1
        assert_two_trees(automaton.grammar, example) if example.fetch(:unifying)
      end
    end
    assert_equal 2, seen.length
  end

  def test_an_example_without_two_trees_leads_to_the_conflict
    count = 0
    each_automaton(150) do |automaton|
      lengths = shortest_lengths(automaton.grammar)
      Ibex::LALR::Counterexample.new(automaton, max_tokens: 1, max_configurations: 5).all.each do |example|
        next if example.fetch(:unifying)

        count += 1
        assert_reaches_conflict(automaton, example, lengths)
      end
    end
    assert_operator count, :>, 100
  end

  def test_the_ambiguity_check_finds_every_grammar_with_a_short_ambiguous_sentence
    seen = Hash.new(0)
    each_automaton(150) do |automaton|
      status = ambiguity(automaton)
      seen[status] += 1
      next unless status == "no_ambiguity_found_within_bounds"

      assert_nil shortest_ambiguous_sentence(automaton.grammar), automaton.grammar.productions.map(&:to_h).inspect
    end
    assert_equal %w[ambiguous inconclusive no_ambiguity_found_within_bounds], seen.keys.sort

    automaton = automaton(THREE_ACTIONS, :lalr)
    assert_equal ["ambiguous", %w[B A A A]], [ambiguity(automaton), shortest_ambiguous_sentence(automaton.grammar)]
  end

  private

  def each_automaton(count)
    random = Random.new(1)
    count.times { yield automaton(source(random), %i[lalr ielr lr1 slr].sample(random: random)) }
  end

  def automaton(source, algorithm)
    grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "random.y").parse).normalize
    Ibex::LALR::Builder.new(grammar, algorithm: algorithm).build
  end

  def ambiguity(automaton)
    Ibex::Codegen::Ambiguity.new(automaton, max_tokens: 6, max_configurations: 3000).to_h.fetch(:status)
  end

  def source(random)
    rules = %w[s x y].map do |name|
      alternatives = Array.new(random.rand(1..3)) do
        Array.new(random.rand(0..3)) { (random.rand < 0.55 ? TERMINALS : %w[s x y]).sample(random: random) }.join(" ")
      end
      "#{name}: #{alternatives.uniq.join(' | ')}\n"
    end
    "class RandomConflicts\ntoken A B\nrule\n#{rules.join}end\n"
  end

  def assert_reaches_conflict(automaton, example, lengths)
    grammar = automaton.grammar
    path = example.fetch(:symbol_path)
    state = path.reduce(automaton.entry_states.fetch(grammar.start)) do |id, name|
      automaton.states.fetch(id).transitions.fetch(grammar.symbol(name).id)
    end
    sentence = example.fetch(:sentence)

    assert_equal example.fetch(:state), state
    assert_includes automaton.states.fetch(state).conflicts.map { |conflict| conflict[:symbol] }, sentence.last
    assert_equal sentence.length - 1, example.fetch(:lookahead_index)
    # A symbol that derives no sentence has no tokens in the example.
    assert_equal path.sum { |name| lengths.fetch(name, 0) }, sentence.length - 1
  end

  def shortest_lengths(grammar)
    lengths = TERMINALS.to_h { |name| [name, 1] }
    loop do
      before = lengths.dup
      grammar.productions.each do |production|
        names = [production.lhs, *production.rhs].map { |id| grammar.symbol_by_id(id).name }
        next unless names.drop(1).all? { |name| lengths.key?(name) }

        lengths[names.first] = [lengths[names.first], names.drop(1).sum { |name| lengths[name] }].compact.min
      end
      return lengths if lengths == before
    end
  end

  def assert_two_trees(grammar, example)
    trees = example.fetch(:interpretations).map { |interpretation| interpretation.fetch(:tree) }

    assert_equal 2, trees.uniq.length
    trees.each do |tree|
      assert_equal grammar.start, tree.fetch(:symbol)
      assert_equal example.fetch(:sentence), leaves(grammar, tree)
    end
  end

  def leaves(grammar, tree)
    return [tree.fetch(:token)] if tree.key?(:token)

    production = grammar.productions.fetch(tree.fetch(:production))
    names = [production.lhs, *production.rhs].map { |id| grammar.symbol_by_id(id).name }
    nodes = [tree, *tree.fetch(:children)]
    assert_equal(names, nodes.map { |node| node.fetch(:symbol) })
    tree.fetch(:children).flat_map { |child| leaves(grammar, child) }
  end

  def shortest_ambiguous_sentence(grammar)
    (0..4).each do |length|
      sentences = length.zero? ? [[]] : TERMINALS.product(*[TERMINALS] * (length - 1))
      found = sentences.find { |sentence| tree_count(grammar, sentence) > 1 }
      return found if found
    end
    nil
  end

  # Grows the number of trees for every part of the sentence until it does not change. Two stand for more.
  def tree_count(grammar, sentence)
    counts = {}
    loop do
      parts = grammar.productions.product((0..sentence.length).to_a)
      following = parts.each_with_object({}) do |(production, from), found|
        ways(grammar, production, from, sentence, counts).each do |to, count|
          key = [grammar.symbol_by_id(production.lhs).name, from, to]
          found[key] = [found.fetch(key, 0) + count, 2].min
        end
      end
      return counts.fetch([grammar.start, 0, sentence.length], 0) if following == counts

      counts = following
    end
  end

  def ways(grammar, production, from, sentence, counts)
    production.rhs.reduce({ from => 1 }) do |ends, id|
      symbol = grammar.symbol_by_id(id)
      ends.each_with_object(Hash.new(0)) do |(position, count), found|
        if symbol.terminal?
          found[position + 1] += count if sentence[position] == symbol.name
        else
          (position..sentence.length).each do |to|
            trees = counts.fetch([symbol.name, position, to], 0)
            found[to] += count * trees if trees.positive?
          end
        end
      end
    end
  end
end
