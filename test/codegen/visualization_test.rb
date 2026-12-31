# frozen_string_literal: true

require_relative "../test_helper"

class VisualizationTest < Minitest::Test
  def automaton
    source = <<~GRAMMAR
      class P
      rule
      start: start TOKEN | TOKEN
      end
    GRAMMAR
    ast = Ibex::Frontend::Parser.new(source, file: "visual.y").parse
    Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
  end

  def conflicted_automaton
    source = "class P\nexpect 1\nrule\nstart: start start | TOKEN\nend\n"
    ast = Ibex::Frontend::Parser.new(source, file: "conflict.y").parse
    Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
  end

  def test_dot_is_a_linked_graph
    dot = Ibex::Codegen::Dot.render(automaton)
    assert dot.start_with?("digraph ibex_automaton")
    assert_includes dot, "state_0 -> state_"
    assert_includes dot, "label=\"TOKEN\""
  end

  def test_mermaid_is_a_linked_graph
    mermaid = Ibex::Codegen::Mermaid.render(automaton)
    assert mermaid.start_with?("flowchart LR\n")
    assert_includes mermaid, "state_0"
    assert_match(/state_0 -->\|"TOKEN"\| state_\d+/, mermaid)
  end

  def test_dot_has_every_state_edge_and_conflict
    [automaton, conflicted_automaton].each do |graph|
      header, *lines, footer = Ibex::Codegen::Dot.render(graph).lines(chomp: true)
      assert_equal ["digraph ibex_automaton {", "}"], [header, footer]
      nodes = captures(lines, /\A  state_(\d+) \[label="State \1"(, color=red)?\];\z/)
      edges = captures(lines, /\A  state_(\d+) -> state_(\d+) \[label="(.+)"\];\z/)
      assert_graph graph, nodes.map(&:first), edges.map { |from, to, name| [from, name, to] },
                   nodes.select(&:last).map(&:first)
    end
  end

  def test_mermaid_has_every_state_edge_and_conflict
    [automaton, conflicted_automaton].each do |graph|
      lines = Ibex::Codegen::Mermaid.render(graph).lines(chomp: true)
      assert_graph graph, captures(lines, /\A  state_(\d+)\["State \1"\]\z/).flatten,
                   captures(lines, /\A  state_(\d+) -->\|"(.+)"\| state_(\d+)\z/),
                   captures(lines, /\A  class state_(\d+) conflict;\z/).flatten
    end
  end

  # Mermaid reads brackets, a bar, and a backquote in a label as syntax, unless the label is quoted or they are escaped.
  def test_mermaid_quotes_and_escapes_each_label
    source = "class P\nrule\ns: '(' '[' '{' '|' '#' '<' '&' '`' '\\\\' '\"'\nend\n"
    grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "labels.y").parse).normalize
    mermaid = Ibex::Codegen::Mermaid.render(Ibex::LALR::Builder.new(grammar).build)
    labels = mermaid.scan(/-->\|"([^"]+)"\| state/).flatten

    expected = "'(' '[' '{' '|' '#35;' '#lt;' '#amp;' '#96;' '#92;#92;' '#quot;'"
    assert_equal expected, (labels.uniq - %w[s $eof]).join(" ")
  end

  def test_html_is_self_contained_and_navigable
    html = Ibex::Codegen::HTML.render(automaton)
    assert_includes html, 'id="state-0"'
    assert_includes html, 'href="#rules"'
    assert_includes html, 'id="rule-0"'
    assert_includes html, 'id="state-search"'
    assert_includes html, 'id="conflict-only"'
    assert_includes html, 'id="conflict-neighborhood"'
    assert_includes html, "data-neighbors="
    refute_match(%r{https?://}, html)
  end

  def test_html_and_mermaid_highlight_conflicting_states
    conflicted = conflicted_automaton
    conflict_state = conflicted.states.find { |state| !state.conflicts.empty? }

    html = Ibex::Codegen::HTML.render(conflicted)
    assert_includes html, "state conflict-state"
    assert_includes html, "<option value=\"#{conflict_state.id}\">State #{conflict_state.id}</option>"

    mermaid = Ibex::Codegen::Mermaid.render(conflicted)
    assert_includes mermaid, "class state_#{conflict_state.id} conflict;"
    assert_includes mermaid, "classDef conflict"
  end

  def test_html_conflict_neighborhood_contains_exactly_one_hop
    conflicted = conflicted_automaton
    conflict_state = conflicted.states.find { |state| !state.conflicts.empty? }
    html = Ibex::Codegen::HTML.render(conflicted)
    neighbor_ids = html.match(/id="state-#{conflict_state.id}"[^>]+data-neighbors="([^"]+)"/)[1].split.map(&:to_i)
    incoming = conflicted.states.filter_map do |state|
      state.id if state.transitions.value?(conflict_state.id)
    end
    expected_neighbors = ([conflict_state.id] + conflict_state.transitions.values + incoming).uniq.sort
    assert_equal expected_neighbors, neighbor_ids
  end

  def test_html_describes_each_conflict_with_links
    source = "class P\nprechigh\nleft '+'\npreclow\nrule\ns: e | b\ne: e '+' e | e '-' e | A\nb: A\nend\n"
    ast = Ibex::Frontend::Parser.new(source, file: "conflicts.y").parse
    html = Ibex::Codegen::HTML.render(Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build)
    conflicts = html.scan(%r{<li class="conflict">.*?</li>}).map { |line| line.gsub(/<[^>]+>/, "") }

    assert_equal(
      ["state N: reduce/reduce on $eof: reduce by rule 4 or reduce by rule 5; chosen: rule 4 (definition order)",
       "state N: shift/reduce on '+': shift to state N or reduce by rule 2; chosen: reduce (associativity)",
       "state N: shift/reduce on '+': shift to state N or reduce by rule 3; chosen: shift (default shift)",
       "state N: shift/reduce on '-': shift to state N or reduce by rule 2; chosen: shift (default shift)",
       "state N: shift/reduce on '-': shift to state N or reduce by rule 3; chosen: shift (default shift)"],
      conflicts.map { |line| line.gsub(/state \d+/, "state N") }.sort
    )
    links = html.scan(/<a href="#([^"]+)"/).flatten.uniq
    assert_empty links - html.scan(/ id="([^"]+)"/).flatten
  end

  def test_dot_labels_escape_backslashes_and_quotes
    source = "class P\npragma extended\ntoken A B\ndisplay A \"back\\\\\"\ndisplay B \"\\\\n\\\"\"\nrule\ns: A B\nend\n"
    ast = Ibex::Frontend::Parser.new(source, file: "labels.y", mode: :extended).parse
    grammar = Ibex::Normalizer.new(ast, mode: :extended).normalize
    labels = Ibex::Codegen::Dot.render(Ibex::LALR::Builder.new(grammar).build).scan(/-> .*\[label="(.*)"\];$/).flatten

    assert_equal ["back\\", "\\n\""], grammar.symbols.filter_map(&:display_name)
    assert_equal ["\\\\n\\\"", "back\\\\", "s"], labels.sort
  end

  def test_reports_render_extended_ebnf_instead_of_internal_helper_names
    source = <<~GRAMMAR
      class Extended
      rule
      start: (A B)? C+ separated_list(D, ',')
      end
    GRAMMAR
    ast = Ibex::Frontend::Parser.new(source, file: "extended.y", mode: :extended).parse
    extended = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast, mode: :extended).normalize).build

    outputs = [
      Ibex::Codegen::Report.render(extended),
      Ibex::Codegen::Dot.render(extended),
      Ibex::Codegen::Mermaid.render(extended),
      Ibex::Codegen::HTML.render(extended)
    ]
    outputs.each do |output|
      assert_includes output, "(A B)?"
      assert_includes output, "C+"
      assert_includes output, "separated_list(D, ',')"
      refute_match(/\$(?:optional|plus|separated_list)_\d+/, output)
    end
  end

  def test_reports_fall_back_to_internal_names_for_older_schema_v1_origins
    source = "class Extended\nrule\nstart: A?\nend\n"
    ast = Ibex::Frontend::Parser.new(source, file: "extended.y", mode: :extended).parse
    grammar = Ibex::Normalizer.new(ast, mode: :extended).normalize
    data = JSON.parse(Ibex::IR::Serialize.dump(grammar))
    data.fetch("productions").each { |production| production.fetch("origin").delete("expression") }
    legacy_grammar = Ibex::IR::Serialize.load(JSON.generate(data))
    legacy_automaton = Ibex::LALR::Builder.new(legacy_grammar).build

    assert_match(/\$optional_\d+/, Ibex::Codegen::Report.render(legacy_automaton))
  end

  def test_reports_prefer_symbol_display_names
    source = <<~GRAMMAR
      class Displayed
      pragma extended
      display TOKEN "value"
      display start "document"
      rule
      start: TOKEN
      end
    GRAMMAR
    ast = Ibex::Frontend::Parser.new(source, file: "displayed.y").parse
    displayed = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build

    report = Ibex::Codegen::Report.render(displayed)
    assert_includes report, "$accept -> • document"
    refute_includes report, "$accept -> • start"

    [report, Ibex::Codegen::Dot.render(displayed),
     Ibex::Codegen::HTML.render(displayed)].each do |output|
      assert_includes output, "value"
      refute_includes output, "TOKEN"
    end
  end

  private

  def captures(lines, pattern) = lines.filter_map { |line| line.match(pattern)&.captures }

  def assert_graph(graph, states, edges, conflicts)
    names = graph.grammar.symbols.to_h { |symbol| [symbol.id, symbol.name] }
    expected = graph.states.flat_map do |state|
      state.transitions.map { |symbol, target| [state.id.to_s, names[symbol], target.to_s] }
    end
    assert_equal graph.states.map { |state| state.id.to_s }, states
    assert_equal expected, edges
    assert_equal graph.states.reject { |state| state.conflicts.empty? }.map { |state| state.id.to_s }, conflicts
  end
end
