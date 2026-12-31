# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/lsp"
require "tmpdir"

class LSPGrammarDiagnosticsTest < Minitest::Test
  def test_a_grammar_error_after_parsing_is_reported_at_its_position
    with_store do |store, uri|
      assert_equal [[1, 0, 1, "ibex.grammar", "undefined start symbol nope"]],
                   diagnostics(store.open(uri, 1, "class P\nstart nope\nrule\ns: A\nend\n"), uri)
      assert_empty diagnostics(store.change(uri, 2, "class P\nstart s\nrule\ns: A\nend\n"), uri)
    end
  end

  def test_every_grammar_error_has_its_own_position
    with_store do |store, uri|
      found = diagnostics(store.open(uri, 1, "class P\nrule\ns: one\nt: two\nend\n"), uri)

      assert_equal [[2, 3, 1, "ibex.grammar", "undefined nonterminal one"],
                    [3, 3, 1, "ibex.grammar", "undefined nonterminal two"]], found
    end
  end

  def test_grammar_warnings_are_reported_in_the_file_that_causes_them
    with_store do |store, uri, directory|
      File.write(File.join(directory, "part.y"), "fragment\nrule\nitem: A { result = val[2] }\nend\n")
      source = "class P\npragma extended\ntoken A B\ninclude \"part.y\"\nstart s\nrule\ns: item |\nend\n"
      published = store.open(uri, 1, source)

      assert_equal [[2, 0, 2, "ibex.unused_terminal", "unused terminal B"],
                    [7, 0, 4, "ibex.implicit_empty",
                     "implicit empty alternative; write %empty to document intent"]],
                   diagnostics(published, uri).sort
      part = published.find { |entry| entry.fetch(:uri).end_with?("/part.y") }.fetch(:uri)
      assert_equal([[2, 19, "ibex.missing_value"]], diagnostics(published, part).map do |entry|
        entry.values_at(0, 1, 3)
      end)
    end
  end

  def test_a_grammar_that_needs_the_extended_mode_says_so_and_is_still_checked
    with_store do |store, uri|
      source = "class P\ntoken A B\nrule\ns: A*\nend\n"
      hint = [3, 4, 3, "ibex.extended_mode",
              "only the extended mode accepts this grammar: EBNF suffixes require extended mode; " \
              "add `pragma extended` or use --mode=extended"]
      unused = [1, 0, 2, "ibex.unused_terminal", "unused terminal B"]

      assert_equal [unused, hint], diagnostics(store.open(uri, 1, source), uri).sort
      assert_equal [unused], diagnostics(store.change(uri, 2, source.sub("\n", " pragma extended\n")), uri)
      assert_equal [unused], diagnostics(store.change(uri, 3, source.sub("A*", "A")), uri)
    end
  end

  def test_every_error_of_a_fragment_is_reported
    with_store do |store, uri|
      source = "fragment\ntoken ;\nrule\ns: A\nt: )\nend\n"

      assert_equal([[1, 6, 1], [4, 3, 1]], diagnostics(store.open(uri, 1, source), uri).map { |entry| entry.take(3) })
      assert_empty diagnostics(store.change(uri, 2, source.sub("token ;", "").sub(")", "B")), uri)
    end
  end

  def test_unexpected_conflicts_are_reported_at_the_rules_that_lose_them
    with_store do |store, uri|
      rules = "rule\ns: e | a | b\ne: e P e | e M e | N\na: X\nb: X\nend\n"
      expected = [
        [3, 3, 2, "ibex.conflict", "shift/reduce conflict on P, M; the parser shifts instead of reducing this rule"],
        [3, 11, 2, "ibex.conflict", "shift/reduce conflict on P, M; the parser shifts instead of reducing this rule"],
        [5, 3, 2, "ibex.conflict",
         "reduce/reduce conflict on $eof; the parser reduces the earlier rule at line 5 instead of this rule"],
        [5, 3, 2, "ibex.unreduced_production",
         "the parser never reduces this rule of b; the resolution of conflicts always selects another action"]
      ]

      assert_equal expected, diagnostics(store.open(uri, 1, "class P\n#{rules}"), uri).sort
      assert_equal expected.last(2), diagnostics(store.change(uri, 2, "class P expect 4\n#{rules}"), uri).sort
      assert_includes diagnostics(store.change(uri, 3, "class P expect 5\n#{rules}"), uri),
                      [0, 0, 2, "ibex.conflict", "4 shift/reduce conflicts; expected 5"]
    end
  end

  def test_ruby_errors_of_actions_and_reduce_expectations_are_reported
    with_store do |store, uri|
      found = diagnostics(store.open(uri, 1, "class P\nrule\ns: A { 1 + }\nend\n"), uri)
      assert_equal [[2, 5, 2, "ibex.invalid_action", "the action is not valid Ruby"]], found

      counts = [1, 2].to_h do |expected|
        source = "class P\npragma extended\nexpect_rr #{expected}\nrule\ns: a | b\na: X\nb: X\nend\n"
        messages = diagnostics(store.change(uri, expected + 1, source), uri).map(&:last)
        [expected, messages.grep(%r{\A1 reduce/reduce conflicts?; expected})]
      end
      assert_equal({ 1 => [], 2 => ["1 reduce/reduce conflicts; expected 2"] }, counts)
    end
  end

  def test_a_large_grammar_is_checked_for_conflicts_when_it_is_opened_or_saved
    alternatives = Array.new(Ibex::LSP::GrammarDiagnostics::LIVE_PRODUCTIONS) { |index| "T#{index}" }.join(" | ")
    source = "class P\nrule\ns: e | #{alternatives}\ne: e P e | N\nend\n"
    with_store do |store, uri|
      assert_equal 1, diagnostics(store.open(uri, 1, source), uri).length
      assert_empty diagnostics(store.change(uri, 2, source.sub("| N", "| N N")), uri)
      assert_equal 1, diagnostics(store.save(uri), uri).length
      moved = source.sub("| N", "| N N { 1 }").sub("rule", "\nrule")
      assert_equal([4], diagnostics(store.change(uri, 3, moved), uri).map(&:first))
    end
  end

  def test_conflicts_follow_each_edit
    source = "class P\nprechigh\nleft A\npreclow\nexpect 0\nrule\ns: s A s | s B s | N { 1 }\nend\n"
    edits = [source, source.sub("1", "2"), "\n#{source}", source.sub("left A", "left A B"),
             source.sub("left A", "nonassoc A"), source.sub("expect 0", "expect 3"),
             source.sub("s B s", "s B N"), source]
    with_store do |store, uri|
      store.open(uri, 1, source)
      edits.each_with_index do |edit, index|
        with_store do |fresh, other|
          assert_equal diagnostics(fresh.open(other, 1, edit), other),
                       diagnostics(store.change(uri, index + 2, edit), uri), edit
        end
      end
    end
  end

  private

  def with_store
    Dir.mktmpdir("ibex-lsp-grammar") do |directory|
      loader = Ibex::Frontend::SourceLoader.new
      root = "file://#{TestURI::PARSER.escape(directory)}"
      yield Ibex::LSP::DocumentStore.new(Ibex::LSP::Workspace.new([root], loader), loader), "#{root}/g.y", directory
    end
  end

  def diagnostics(publications, uri)
    publications.find { |entry| entry.fetch(:uri) == uri }.fetch(:diagnostics).map do |entry|
      start = entry.dig("range", "start")
      [start.fetch("line"), start.fetch("character"), *entry.values_at("severity", "code", "message")]
    end
  end
end
