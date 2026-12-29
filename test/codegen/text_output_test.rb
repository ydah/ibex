# frozen_string_literal: true

require_relative "../test_helper"

# Compares complete passages of the output that people read, because a missing line is easy to overlook.
class TextOutputTest < Minitest::Test
  GRAMMAR = <<~GRAMMAR
    class Sum
    pragma extended
    start sum pair
    token NUM
    display NUM "number"
    rule
    ## Adds numbers.
    sum: sum '+' sum | NUM
    pair: sum sum |
    end
  GRAMMAR
  SHIFT_TREE = [
    "sum (production 0)", "  sum (production 1)", "    number", "  '+'", "  sum (production 0)",
    "    sum (production 1)", "      number", "    '+'", "    sum (production 1)", "      number"
  ].freeze
  REDUCE_TREE = [
    "sum (production 0)", "  sum (production 0)", "    sum (production 1)", "      number", "    '+'",
    "    sum (production 1)", "      number", "  '+'", "  sum (production 1)", "    number"
  ].freeze
  EXPLANATION = <<~TEXT
    Matched conflicts: 1

    Conflict 1: state 8, shift/reduce, token '+'
      1. Reach state 8 with the witness prefix.
         Unifying counterexample: number '+' number • '+' number
      2. The lookahead permits these competing actions:
         - shift to state 6
         - reduce by production 0
      3. Resolution: default_shift chose shift.
      Competing derivations:
        1. shift
           sum (production 0)
           |- sum (production 1)
           |  `- number
           |- '+'
           `- sum (production 0)
              |- sum (production 1)
              |  `- number
              |- '+'
              `- sum (production 1)
                 `- number
        2. reduce
           sum (production 0)
           |- sum (production 0)
           |  |- sum (production 1)
           |  |  `- number
           |  |- '+'
           |  `- sum (production 1)
           |     `- number
           |- '+'
           `- sum (production 1)
              `- number

  TEXT

  def test_report_shows_items_actions_gotos_and_counterexamples
    report = Ibex::Codegen::Report.render(automaton)

    assert report.start_with?("Algorithm: lalr1\nStates: 9\nEntries: sum=0, pair=1\n\nState 0\n"), report
    assert_includes report, <<~TEXT
      State 1
        $accept -> • <entry> [$eof]
        sum -> • sum '+' sum [number, '+']
        sum -> • number [number, '+']
        pair -> • sum sum [$eof]
        pair -> • [$eof]
        on $eof: reduce 3
        on number: shift 2
        goto sum: 4
        goto pair: 5

      State 2
    TEXT
    assert report.end_with?(<<~TEXT), report
      State 8
        sum -> sum • '+' sum [$eof, number, '+']
        sum -> sum '+' sum • [$eof, number, '+']
        on $eof: reduce 0
        on number: reduce 0
        on '+': shift 6
        conflict: {type: :shift_reduce, symbol: "'+'", shift_to: 6, reduce: 0, resolution: {by: :default_shift, chose: :shift}, entries: ["sum", "pair"]}
        unifying counterexample: number '+' number • '+' number
          shift derivation:
      #{indent(SHIFT_TREE, 6)}
          reduce derivation:
      #{indent(REDUCE_TREE, 6)}

      Conflicts: 1 shift/reduce, 0 reduce/reduce
    TEXT
  end

  def test_report_of_one_start_symbol_names_it_and_has_no_entries_line
    report = Ibex::Codegen::Report.render(automaton(GRAMMAR.sub("start sum pair", "start sum")))

    refute_includes report, "Entries:"
    assert_includes report, "State 0\n  $accept -> • sum [$eof]\n"
  end

  def test_a_conflict_shows_the_display_name_of_its_token
    named = automaton("class A\npragma extended\ntoken PLUS\ndisplay PLUS \"plus\"\nrule\ns: s PLUS s | N\nend\n")

    assert_includes Ibex::Codegen::Report.render(named), '  conflict: {type: :shift_reduce, symbol: "plus", '
    assert_match(%r{<li class="conflict"><a href="#state-4">state 4</a>: .*<code>plus</code>}, Ibex::Codegen::HTML.render(named))
  end

  def test_explanation_shows_the_selection_and_both_derivations
    text = Ibex::Codegen::Explain.new(automaton, state: 8, token: "number").render_text
    assert_includes text, "State selector: 8\nToken selector: NUM (display \"number\")"
    assert_includes text, "Matched conflicts: 0\n"

    text = Ibex::Codegen::Explain.new(automaton).render_text
    assert_includes text, "State selector: all\nToken selector: all\n"
    assert text.end_with?(EXPLANATION), text
  end

  def test_html_links_states_items_rules_and_conflicts
    html = Ibex::Codegen::HTML.render(automaton)

    assert_includes html, <<~HTML
      <section class="state" id="state-3" data-state-id="3" data-neighbors="0 3 6">
      <h2>State 3</h2>
      <ul><li>'+' → <a href="#state-6">state 6</a></li></ul><ul><li><code>$accept</code></li><li><a href="#rule-0">rule 0</a> <code>sum → sum • '+' sum</code></li></ul></section>
    HTML
    assert_includes html, <<~HTML
      <h2 id="rules">Rules</h2><p id="rule-0"><strong>0</strong> <code>sum → sum '+' sum</code></p><p id="rule-1"><strong>1</strong> <code>sum → number</code></p><p id="rule-2"><strong>2</strong> <code>pair → sum sum</code></p><p id="rule-3"><strong>3</strong> <code>pair → </code></p>
    HTML
    assert_match(%r{<ul><li class="conflict"><a href="#state-8">state 8</a>: .*<code>'\+'</code>.*</li></ul>$}, html)
    assert_includes html, '<option value="">All states</option><option value="8">State 8</option></select>'
    assert_includes html, ".conflict-state{background:"
    assert_includes html, 'search.addEventListener("input", update);'
    unambiguous = automaton("class One\nrule\nstart: A\nend\n")
    assert_includes Ibex::Codegen::HTML.render(unambiguous), "Conflicts</h2><p>None</p>"
  end

  def test_markdown_lists_the_alternatives_of_each_rule
    grammar = automaton(GRAMMAR.sub("'+'", "PLUS")).grammar

    assert_equal <<~MARKDOWN, Ibex::Codegen::Documentation.render(grammar, format: :markdown)
      # Sum grammar

      ## `sum`

      > Adds numbers\\.

      Alternatives:

      - `sum` `PLUS` `sum`
      - `number`

      ## `pair`

      Alternatives:

      - `sum` `sum`
      - ε
    MARKDOWN
  end

  def test_ambiguity_check_lists_each_result
    text = Ibex::Codegen::Ambiguity.new(automaton, unresolved: true).render_text

    assert_equal ["Algorithm: lalr1", "Conflict selector: unresolved"], text.lines(chomp: true)[1, 2]
    assert_match(<<~TEXT.then { |expected| /#{Regexp.escape(expected).sub('COUNT', '\d+')}\z/ }, text)

      1. State 8, shift_reduce, token '+'
         Result: ambiguous
         Sentence: number '+' number '+' number
         Explored configurations: COUNT
    TEXT
  end

  private

  def automaton(source = GRAMMAR)
    ast = Ibex::Frontend::Parser.new(source, file: "sum.y", mode: :extended).parse
    Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast, mode: :extended).normalize).build
  end

  def indent(lines, width)
    lines.map { |line| "#{' ' * width}#{line}" }.join("\n")
  end
end
