# frozen_string_literal: true

require_relative "test_helper"
require "ibex/metrics"

# Counts recursion again by following every reference between rules.
class MetricsRecursionTest < Minitest::Test
  def test_recursion_of_random_grammars
    random = Random.new(1)
    depths = Array.new(60) do
      names = Array.new(random.rand(1..6)) { |index| "n#{index}" }
      references = names.to_h { |name| [name, names.select { random.rand(4).zero? }] }
      grammar = metrics(references).fetch(:grammar)
      reached = names.to_h { |name| [name, reachable(references, name)] }

      assert_equal names.select { |name| reached.fetch(name).include?(name) }, grammar.fetch(:recursive_nonterminals)
      depth = names.map { |name| depth(reached, name) }.max
      assert_equal depth, grammar.fetch(:recursion_component_depth), references
      depth
    end
    assert_operator depths.uniq.length, :>, 3
  end

  def test_counts_of_a_small_grammar
    result = metrics({ "n0" => %w[n1 n1], "n1" => [] })

    assert_equal({ terminals: 6, nonterminals: 2 }, result.fetch(:symbols))
    assert_equal(
      { rules: 2, alternatives: 6, average_alternatives_per_rule: 3.0, maximum_branching: 4, epsilon_productions: 0,
        recursive_nonterminals: [], recursion_component_depth: 2, warnings: 0 }, result.fetch(:grammar)
    )
  end

  private

  def metrics(references)
    rules = references.map do |name, targets|
      alternatives = ["A", *targets.map.with_index { |target, index| "B#{index} #{target}" }, "C"]
      "#{name}: #{alternatives.join(' | ')}\n"
    end
    ast = Ibex::Frontend::Parser.new("class P\nrule\n#{rules.join}end\n", file: "metrics.y").parse
    Ibex::Metrics.new(Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build).to_h
  end

  def reachable(references, name, found = [])
    references.fetch(name).each_with_object(found) do |target, all|
      next if all.include?(target)

      all << target
      reachable(references, target, all)
    end
  end

  # Rules that reach each other count once.
  def depth(reached, name)
    below = reached.fetch(name).reject { |target| target == name || reached.fetch(target).include?(name) }
    1 + (below.map { |target| depth(reached, target) }.max || 0)
  end
end
