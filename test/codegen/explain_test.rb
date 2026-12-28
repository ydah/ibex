# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/codegen/explain"
require "json"

# The document and the text explain the same conflicts, and every tree follows the rules of the grammar.
class CodegenExplainTest < Minitest::Test
  RULES = [
    "s: e\ne: e '+' e | e '*' e | N",
    "s: IF s | IF s ELSE s | X",
    "s: a | b | s X\na: X\nb: X",
    "s: x y\nx: | x X\ny: | X y",
    "s: a X Y | b X Z\na: N\nb: N",
    "s: | s s | X"
  ].freeze
  TITLES = { "unifying_counterexample" => "Unifying counterexample",
             "nonunifying_witness" => "Nonunifying reachability witness",
             "inconclusive" => "Inconclusive reachability witness" }.freeze

  def test_the_text_follows_from_the_document
    kinds = each_report do |automaton, explain, document|
      lines = document.fetch("conflicts").each_with_index.flat_map { |conflict, index| text(conflict, index + 1) }
      expected = lines.empty? ? ["No conflicts matched the selectors."] : lines
      assert_equal expected, explain.render_text.lines(chomp: true).drop(7), automaton.algorithm
    end
    assert_equal TITLES.keys.sort, kinds.uniq.sort
  end

  def test_every_tree_follows_the_rules_and_the_kind_of_its_action
    each_report do |automaton, _explain, document|
      document.fetch("conflicts").each do |conflict|
        witness = conflict.fetch("witness")
        sentence = witness.fetch("sentence").map { |symbol| symbol.fetch("name") }
        actions = witness.fetch("interpretations").map do |interpretation|
          read = leaves(automaton.grammar, interpretation.fetch("tree"))
          assert_equal sentence, read if witness.fetch("kind") == "unifying_counterexample"
          interpretation.except("tree")
        end
        alternatives = conflict.fetch("alternatives")
        # The search does not shift $eof but accepts, so its derivation has no state.
        alternatives += [{ "kind" => "shift" }] if conflict.dig("token", "name") == "$eof"
        assert_empty actions - alternatives, conflict.inspect
      end
    end
  end

  def test_the_summary_counts_each_kind
    each_report do |_automaton, _explain, document|
      kinds = document.fetch("conflicts").map { |conflict| conflict.dig("witness", "kind") }.tally
      kinds.default = 0
      assert_equal(
        { "matched_conflicts" => kinds.values.sum, "unifying_counterexamples" => kinds["unifying_counterexample"],
          "nonunifying_witnesses" => kinds["nonunifying_witness"], "inconclusive_searches" => kinds["inconclusive"] },
        document.fetch("summary")
      )
    end
  end

  def test_a_token_is_selected_by_its_name_or_its_display_name
    source = "class P\npragma extended\ntoken PLUS \"plus\"\ntoken A \"same\"\ntoken B \"same\"\n" \
             "rule\ne: e PLUS e | e A e | e B e | N\nend\n"
    automaton = build(source, :lalr)
    by_name, by_display = %w[PLUS plus].map { |token| Ibex::Codegen::Explain.new(automaton, token: token) }

    assert_equal by_name.to_h.fetch(:conflicts), by_display.to_h.fetch(:conflicts)
    assert_equal([{ name: "PLUS", display_name: "plus", label: "plus" }] * 3,
                 by_name.to_h.fetch(:conflicts).map { |conflict| conflict.fetch(:token) })
    assert_equal 'Token selector: PLUS (display "plus")', by_name.render_text.lines(chomp: true).fetch(3)
    assert_equal 'Token selector: PLUS (display "plus"), selected by "plus"',
                 by_display.render_text.lines(chomp: true).fetch(3)
    { "same" => 'token display name "same" is ambiguous; use one of: A, B',
      "none" => 'unknown token "none"; use a grammar token name or an exact display name' }.each do |token, message|
      error = assert_raises(Ibex::Error) { Ibex::Codegen::Explain.new(automaton, token: token) }
      assert_equal "(cli):1:1: #{message}", error.message
    end
  end

  private

  def each_report
    RULES.product(%i[slr lalr lr1], [2, 5000]).flat_map do |rules, algorithm, limit|
      automaton = build("class P\nrule\n#{rules}\nend\n", algorithm)
      explain = Ibex::Codegen::Explain.new(automaton, max_configurations: limit)
      document = JSON.parse(JSON.generate(explain.to_h))
      yield automaton, explain, document
      document.fetch("conflicts").map { |conflict| conflict.dig("witness", "kind") }
    end
  end

  def build(source, algorithm)
    grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "explain.y").parse).normalize
    Ibex::LALR::Builder.new(grammar, algorithm: algorithm).build
  end

  def text(conflict, number)
    state, type, token, resolution, witness = conflict.values_at("state", "type", "token", "resolution", "witness")
    sentence = witness.fetch("sentence").map { |symbol| symbol.fetch("label") }
    sentence.insert(witness.fetch("lookahead_index"), "•")
    derivations = witness.fetch("interpretations").each_with_index.flat_map do |interpretation, index|
      kind = accept?(token, interpretation) ? "accept" : interpretation.fetch("kind")
      ["    #{index + 1}. #{kind}", *tree(interpretation.fetch("tree"), " " * 7, "", "")]
    end
    ["Conflict #{number}: state #{state}, #{type.tr('_', '/')}, token #{token.fetch('name')}",
     "  1. Reach state #{state} with the witness prefix.",
     "     #{TITLES.fetch(witness.fetch('kind'))}: #{sentence.join(' ')}",
     "  2. The lookahead permits these competing actions:",
     *conflict.fetch("alternatives").map { |alternative| "     - #{action(token, alternative)}" },
     "  3. Resolution: #{resolution.fetch('by')} chose #{resolution.fetch('chose')}.",
     "  Competing derivations:", *derivations, *remark(witness), ""]
  end

  def accept?(token, action) = token.fetch("name") == "$eof" && action.fetch("kind") == "shift"

  def action(token, alternative)
    return "accept" if accept?(token, alternative)
    return "shift to state #{alternative.fetch('state')}" if alternative.fetch("kind") == "shift"

    "reduce by production #{alternative.fetch('production')}"
  end

  def remark(witness)
    explored = witness.dig("search", "explored")
    { "inconclusive" => ["  Search exhausted after #{explored} configurations; classification is inconclusive."],
      "nonunifying_witness" => ["  The search found no shared sentence within the configured budget; " \
                                "this witness is deterministic."] }.fetch(witness.fetch("kind"), [])
  end

  def tree(node, prefix, branch, below)
    symbol = node["symbol"] || node["token"] || node
    production = " (production #{node['production']})" if node["production"]
    children = node.fetch("children", [])
    [prefix + branch + symbol.fetch("label") + production.to_s,
     *children.each_with_index.flat_map do |child, index|
       last = index == children.length - 1
       tree(child, prefix + below, last ? "`- " : "|- ", last ? "   " : "|  ")
     end]
  end

  def leaves(grammar, node)
    name = (node["symbol"] || node["token"] || node).fetch("name")
    return [name] unless node["production"]

    production = grammar.productions.fetch(node.fetch("production"))
    children = node.fetch("children")
    assert_equal grammar.symbol_by_id(production.lhs).name, name
    assert_equal(production.rhs.map { |id| grammar.symbol_by_id(id).name },
                 children.map { |child| (child["symbol"] || child["token"] || child).fetch("name") })
    children.flat_map { |child| leaves(grammar, child) }
  end
end
