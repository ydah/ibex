# frozen_string_literal: true

require_relative "../test_helper"

class ImpactGraphTest < Minitest::Test
  def test_follow_first_edge_tracks_first_to_follow_propagation
    grammar = normalize(<<~GRAMMAR)
      class P
      rule
      start: left right
      left: 'a'
      right: 'b'
      end
    GRAMMAR
    graph = Ibex::Impact::Graph.new(grammar)
    edge = graph.edges(:follow_first).find do |candidate|
      grammar.symbol_by_id(candidate.source).name == "right" &&
        grammar.symbol_by_id(candidate.target).name == "left"
    end

    refute_nil edge
    assert_equal :follow_first, edge.kind
    assert_equal 0, edge.production
  end

  def test_edge_order_is_deterministic
    grammar = normalize("class P\nrule\nstart: left right\nleft: 'a'\nright: 'b'\nend\n")
    graph = Ibex::Impact::Graph.new(grammar)

    first = graph.edges(:all).map(&:sort_key)
    second = Ibex::Impact::Graph.new(grammar).edges(:all).map(&:sort_key)
    assert_equal first, second
    assert_equal first.sort, first
  end

  def test_every_edge_has_its_production_and_position
    random = Random.new(5)
    200.times do
      grammar = random_grammar(random)
      graph = Ibex::Impact::Graph.new(grammar)
      expected = expected_edges(grammar)
      expected[:follow] = expected.values_at(:follow_lhs, :follow_first).flatten(1)

      expected.each do |kind, edges|
        assert_equal edges.sort, graph.edges(kind).map { |edge| edge.sort_key.take(4) }, "#{kind}\n#{@source}"
        targets = Array.new(grammar.symbols.length) do |id|
          edges.filter_map { |source, target| target if source == id }.uniq.sort
        end
        assert_equal targets, graph.adjacency(kind).map(&:sort)
      end
    end
  end

  private

  def random_grammar(random)
    names = %w[s t u v]
    rules = names.map do |name|
      bodies = Array.new(random.rand(1..3)) do
        Array.new(random.rand(0..4)) { [*names, "A", "B"].sample(random: random) }.join(" ")
      end
      "#{name}: #{bodies.join(' | ')}\n"
    end
    normalize(@source = "class P\nrule\n#{rules.join}end\n")
  end

  # Follows the definitions of the edges, with its own set of nullable symbols.
  def expected_edges(grammar)
    nullable = []
    grammar.symbols.length.times do
      nullable |= grammar.productions.select { |production| (production.rhs - nullable).empty? }.map(&:lhs)
    end
    edges = { reference: [], first: [], follow_lhs: [], follow_first: [] }
    grammar.productions.each do |production|
      production.rhs.each_index do |index|
        edges_at(production, index, nullable, grammar.nonterminals.map(&:id)).each { |kind, edge| edges[kind] << edge }
      end
    end
    edges
  end

  def edges_at(production, index, nullable, nonterminals)
    lhs = production.lhs
    id, *rest = production.rhs.drop(index)
    return [] unless nonterminals.include?(id)

    edges = [[:reference, [id, lhs, production.id, index]]]
    edges << [:first, [id, lhs, production.id, index]] if (production.rhs.take(index) - nullable).empty?
    edges << [:follow_lhs, [lhs, id, production.id, index]] if (rest - nullable).empty?
    rest.each_with_index do |other, offset|
      next unless nonterminals.include?(other) && (rest.take(offset) - nullable).empty?

      edges << [:follow_first, [other, id, production.id, index + 1 + offset]]
    end
    edges
  end

  def normalize(source)
    ast = Ibex::Frontend::Parser.new(source, file: "impact.y").parse
    Ibex::Normalizer.new(ast).normalize
  end
end
