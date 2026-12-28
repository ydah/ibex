# frozen_string_literal: true

require_relative "test_helper"
require "ibex/samples"

# Compares the search for the shortest derivations with an enumeration of every small derivation tree.
class ShortestDerivationsTest < Minitest::Test
  # Heights up to this limit are enough, because the lowest tree of a symbol never repeats a symbol on a path.
  HEIGHT = 3

  def test_tokens_and_heights_agree_with_every_small_tree
    random = Random.new(7)
    empty = 0
    400.times do
      grammar = random_grammar(random)
      shortest = Ibex::Samples::ShortestDerivations.new(grammar)
      sizes = tree_sizes(grammar)
      grammar.productions.group_by(&:lhs).each do |symbol_id, productions|
        trees = sizes.fetch(symbol_id)
        empty += 1 if trees.empty?
        assert_equal [trees.map(&:first).min], [shortest.tokens(symbol_id)]
        productions.each { |production| assert_production(shortest, production, sizes) }
        assert_finishing(shortest, productions, sizes)
      end
    end

    assert_operator empty, :>, 20
  end

  private

  def assert_production(shortest, production, sizes)
    trees = trees_of(production, sizes)
    rank = shortest.rank(production)

    assert_equal [trees.map(&:first).min, trees.min],
                 [shortest.production_tokens(production), rank && [rank >> 32, rank & 0xffffffff]]
  end

  def assert_finishing(shortest, productions, sizes)
    height = sizes.fetch(productions.first.lhs).map(&:last).min
    (0..6).each do |budget|
      lowest = productions.select do |production|
        trees_of(production, sizes).any? { |tokens, tree_height| tree_height == height && tokens <= budget }
      end
      finishing = shortest.finishing(productions, budget)
      if lowest.any?
        assert_equal lowest, finishing
      else
        assert_equal 1, finishing.length
      end
    end
  end

  # The token count and the height of every tree up to the limit.
  def tree_sizes(grammar)
    sizes = grammar.symbols.to_h { |symbol| [symbol.id, symbol.terminal? && !symbol.reserved ? [[1, 0]] : []] }
    HEIGHT.times do
      grown = grammar.productions.group_by(&:lhs).transform_values do |productions|
        productions.flat_map { |production| trees_of(production, sizes) }.uniq
      end
      sizes = sizes.merge(grown)
    end
    sizes
  end

  def trees_of(production, sizes)
    first, *others = production.rhs.map { |symbol_id| sizes.fetch(symbol_id) }
    return [[0, 1]] unless first

    first.product(*others).map { |children| [children.sum(&:first), children.map(&:last).max + 1] }.uniq
  end

  def random_grammar(random)
    rules = %w[s a b].map do |name|
      alternatives = Array.new(random.rand(1..3)) do
        Array.new(random.rand(0..3)) { %w[s a b X Y].sample(random: random) }.join(" ")
      end
      "#{name}: #{alternatives.uniq.join(' | ')}\n"
    end
    source = "class P\nrule\n#{rules.join}end\n"
    Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "small.y").parse).normalize
  end
end
