# frozen_string_literal: true

require_relative "../test_helper"
require "json"
require "stringio"
require "tmpdir"

# Changes one rule of small random grammars and compares the propagation with the sets that really change.
class ImpactRandomGrammarsTest < Minitest::Test
  TOKENS = %w[A B C].freeze
  NAMES = %w[s t u v w].freeze
  KINDS = %i[reference first follow].freeze

  def test_changed_sets_are_reached
    random = Random.new(3)
    changed = Hash.new(0)
    300.times do
      rules = NAMES.to_h { |name| [name, alternatives(random)] }
      name = NAMES.sample(random: random)
      edited = rules.merge(name => alternatives(random))
      grammars = [rules, edited].map { |version| grammar(version) }
      # The FOLLOW sets of the symbols in the changed rule depend on the rule itself.
      seeds = { first: [name], follow: ([name] + (rules[name] + edited[name]).flatten) & NAMES }
      seeds.each do |kind, seed_names|
        names = changed_names(grammars, kind)
        changed[kind] += names.length
        grammars.each do |version|
          assert_empty names - reached(version, seed_names, kind), [rules, edited, kind].inspect
        end
      end
    end
    assert_operator changed.values.min, :>, 300
  end

  def test_the_command_reports_the_changes_of_the_sets
    random = Random.new(11)
    30.times do |index|
      rules = NAMES.to_h { |name| [name, alternatives(random)] }
      edited = rules.merge(NAMES.sample(random: random) => alternatives(random))
      edited = without_last_rule(edited) if (index % 3).zero?
      entries = report(source(rules), source(edited)).fetch("symbols").to_h { |entry| [entry["symbol"], entry] }
      NAMES.each do |name|
        assert_entry(expected_sets(grammar(rules), grammar(edited), name), entries[name])
      end
    end
  end

  def test_a_witness_leads_from_a_seed_to_the_symbol
    each_run do |grammar, graph, seeds, kind|
      nodes = Ibex::Impact::Propagation.new(graph).propagate(seeds, kind)
      nodes.each do |id, node|
        assert_equal [id, kind], [node.symbol, node.kind]
        assert_includes node.component, id
        path = [*node.witness.map(&:source), id]
        assert_includes seeds, path.first
        assert_equal path.drop(1), node.witness.map(&:target)
        node.witness.each { |edge| assert_edge(grammar.productions.fetch(edge.production), edge) }
        assert_operator node.distance, :<=, node.witness.length
      end
    end
  end

  def test_a_depth_selects_the_nodes_up_to_that_distance
    each_run do |_grammar, graph, seeds, kind|
      propagation = Ibex::Impact::Propagation.new(graph)
      nodes = propagation.propagate(seeds, kind)
      (0..3).each do |depth|
        expected = nodes.select { |_id, node| node.distance <= depth }.transform_values(&:distance)
        assert_equal expected, propagation.propagate(seeds, kind, max_depth: depth).transform_values(&:distance)
      end
    end
  end

  def test_a_changed_first_set_reaches_the_symbol_before_it
    # FIRST(u) changes with FIRST(v), and it is part of FOLLOW(t).
    version = grammar({ "s" => [%w[t u]], "t" => [%w[A]], "u" => [%w[v]], "v" => [%w[B]], "w" => [%w[s]] })
    nodes = propagate(version, ["v"], :follow).transform_keys { |id| version.symbol_by_id(id).name }

    assert_equal({ "t" => 2, "v" => 0 }, nodes.transform_values(&:distance).sort.to_h)
    assert_equal %i[first follow_first], nodes.fetch("t").witness.map(&:kind)
  end

  def test_arguments
    graph = Ibex::Impact::Graph.new(grammar({ "s" => [%w[A]] }))
    propagation = Ibex::Impact::Propagation.new(graph)
    [-1, 1.5].each do |depth|
      error = assert_raises(ArgumentError) { propagation.propagate([], :first, max_depth: depth) }
      assert_equal "impact depth must be a non-negative integer", error.message
    end
    error = assert_raises(ArgumentError) { propagation.propagate([999], :first) }
    assert_equal "impact seed 999 is not a grammar symbol", error.message
    assert_raises(ArgumentError) { graph.edges(:unknown) }
  end

  private

  def each_run
    random = Random.new(5)
    60.times do
      version = grammar(NAMES.to_h { |name| [name, alternatives(random)] })
      graph = Ibex::Impact::Graph.new(version)
      seeds = NAMES.sample(random.rand(1..2), random: random).map { |name| version.symbol(name).id }
      [*KINDS, :all].each { |kind| yield version, graph, seeds, kind }
    end
  end

  # The production relates the two symbols of an edge in the way that the kind says.
  def assert_edge(production, edge)
    rhs = production.rhs
    case edge.kind
    when :reference, :first then assert_equal [production.lhs, edge.source], [edge.target, rhs.fetch(edge.position)]
    when :follow_lhs then assert_equal [production.lhs, edge.target], [edge.source, rhs.fetch(edge.position)]
    when :follow_first
      assert_equal edge.source, rhs.fetch(edge.position)
      assert_includes rhs.first(edge.position), edge.target
    end
  end

  def report(before, after)
    output = StringIO.new
    Dir.mktmpdir do |directory|
      paths = { "before.y" => before, "after.y" => after }.map do |name, text|
        File.join(directory, name).tap { |path| File.write(path, text) }
      end
      Ibex::CLI.start(["impact", "--kind=reference", "--severity=info", *paths], stdout: output, stderr: StringIO.new)
    end
    JSON.parse(output.string)
  end

  # A symbol without a changed set is reported only if a changed rule uses it.
  def assert_entry(expected, entry)
    kinds = expected.keys.select { |kind| expected[kind]&.values&.any? { |value| value != [] } }
    return assert_empty(kinds) unless entry

    assert_equal [expected, kinds], [entry.fetch("sets"), entry.fetch("kinds") - %w[reference metadata]]
  end

  def without_last_rule(rules)
    rules.except(NAMES.last).transform_values { |list| list.map { |items| items - [NAMES.last] }.uniq }
  end

  def expected_sets(before, after, name)
    versions = [before, after].map do |version|
      symbol = version.symbol(name)
      analysis = Ibex::Analysis::Sets.new(version)
      symbol ? [analysis.first(symbol), analysis.follow(symbol), analysis.nullable?(symbol)] : [[], [], false]
    end
    first, follow, nullable = versions.transpose
    { "first" => change(first), "follow" => change(follow),
      "nullable" => nullable.uniq.length == 1 ? nil : { "before" => nullable.first, "after" => nullable.last } }
  end

  def change((before, after)) = { "added" => after - before, "removed" => before - after }

  def changed_names(grammars, kind)
    before, after = grammars.map { |version| sets(version, kind) }
    NAMES.reject { |name| before.fetch(name) == after.fetch(name) }
  end

  def sets(version, kind)
    analysis = Ibex::Analysis::Sets.new(version)
    NAMES.to_h { |name| [name, analysis.public_send(kind, version.symbol(name)).sort] }
  end

  def reached(version, names, kind)
    propagate(version, names, kind).keys.map { |id| version.symbol_by_id(id).name }
  end

  def propagate(version, names, kind)
    ids = names.map { |name| version.symbol(name).id }
    Ibex::Impact::Propagation.new(Ibex::Impact::Graph.new(version)).propagate(ids, kind)
  end

  def alternatives(random)
    Array.new(random.rand(1..3)) { Array.new(random.rand(0..3)) { (TOKENS + NAMES).sample(random: random) } }.uniq
  end

  def grammar(rules)
    Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source(rules), file: "impact.y").parse).normalize
  end

  def source(rules)
    lines = rules.map { |name, list| "#{name}: #{list.map { |items| items.join(' ') }.join(' | ')}\n" }
    "class P\ntoken #{TOKENS.join(' ')}\nrule\n#{lines.join}end\n"
  end
end
