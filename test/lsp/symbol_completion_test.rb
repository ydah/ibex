# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/lsp"
require "tmpdir"

class LSPSymbolCompletionTest < Minitest::Test
  RULES = %w[start pair item].freeze

  # `^` marks the cursor.
  GRAMMAR = <<~GRAMMAR
    class P < Base
    pragma extended
    token NUM # Comment
    start sta^
    rule
    # Rules
    start: pair(NUM) '+' { Action.new(1) } | NUM:Named
    pair(X): X | item WORD
    %inline item: NUM
    end
    ---- inner
    Constant = 1
  GRAMMAR

  def test_completes_rules_and_terminals_where_a_symbol_can_stand
    ["start sta^", "start: pair(NUM) ^'+'", "start: ^pair", "X | it^em"].each do |place|
      assert_equal RULES, labels(at(place), "rule"), place
    end
    assert_includes labels(at("X | it^em"), "terminal"), "NUM"
    assert_includes labels(at("X | it^em"), "terminal"), "WORD"
    refute_includes labels(at("X | it^em"), "terminal"), "Base"
    assert_equal %w[pair item], labels(at("# Rules\nsta^rt"), "rule")
  end

  def test_offers_nothing_inside_other_text
    ["token NUM # Com^ment", "# Ru^les", "'^+'", "{ Act^ion", "class ^P", "Const^ant", "end\n^----",
     "sta^rt sta"].each do |place|
      assert_empty labels(at(place)), place
    end
  end

  def test_completes_in_an_unfinished_grammar
    { "start: (it^\nitem: NUM\n" => %w[start item], "start: item |\nitem: NUM ^" => %w[start item],
      "item: (\nstart: ^" => %w[item start] }.each do |rules, expected|
      assert_equal expected, labels("class P\nrule\n#{rules}", "rule") | [], rules
    end
    ["start: A { va^", "start: A # A^", "start: 'a^"].each do |rules|
      assert_empty labels("class P\nrule\n#{rules}"), rules
    end
  end

  def test_completes_the_names_that_an_action_can_use
    source = <<~'GRAMMAR'
      class P
      pragma extended
      token NUM Q
      lexer
        on '"' { push_state :S^; emit(:); "push_state :" }
        state STR do
          NUM /./ { self.lexer_state = :; x == :N }
        end
      end
      rule
      s: NUM?:left { f } '+' NUM:right { le + x.le + :le + "le #{ri}" } # le
       | Q:other { o; val[0] }
      end
    GRAMMAR
    plain = source.delete("^")
    names = ->(place) { labels(plain.sub(place.delete("^")) { place }) }

    ["push_state :S^", "lexer_state = :^"].each { |place| assert_equal %w[INITIAL STR], names.call(place), place }
    assert_equal %w[NUM Q], names.call("emit(:^)")
    assert_equal %w[s NUM Q], names.call("s: ^NUM")
    ["{ le^ +", '#{ri^}'].each { |place| assert_equal %w[left right], names.call(place), place }
    assert_equal %w[left], names.call("{ f^ }")
    assert_equal %w[other], names.call("{ o^;")
    ["x.le^", "+ :le^", '"le^ #', "# le^", "x == :N^", "val[0^]", "{^ o;"].each do |place|
      assert_empty names.call(place), place
    end
  end

  def test_completes_the_rules_of_an_included_fragment
    source = "class P\npragma extended\ninclude \"part.y\"\nstart s\nrule\ns: ^\nend\n"

    assert_equal %w[s helper], labels(source, "rule", "part.y" => "fragment\nrule\nhelper: WORD\nend\n")
    assert_equal %w[WORD], labels(source, "terminal", "part.y" => "fragment\nrule\nhelper: WORD\nend\n")
  end

  private

  def at(place)
    source = GRAMMAR.delete("^")
    text = place.delete("^")
    source.sub(text) { place }
  end

  def labels(marked, detail = nil, files = {})
    source = marked.delete("^")
    before = marked[/\A[^^]*/]
    Dir.mktmpdir("ibex-lsp-completion") do |directory|
      files.each { |name, text| File.write(File.join(directory, name), text) }
      loader = Ibex::Frontend::SourceLoader.new
      root = "file://#{TestURI::PARSER.escape(directory)}"
      store = Ibex::LSP::DocumentStore.new(Ibex::LSP::Workspace.new([root], loader), loader)
      store.open("#{root}/g.y", 1, source)
      position = { "line" => before.count("\n"), "character" => before[/[^\n]*\z/].length }
      items = Ibex::LSP::SymbolCompletion.new(store, store.workspace.path("#{root}/g.y")).items(position)
      items.select { |item| detail.nil? || item["detail"] == detail }.map { |item| item["label"] }
    end
  end
end
