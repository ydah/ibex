# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/lsp"
require "stringio"
require "tmpdir"

class LSPWorkspaceSymbolsTest < Minitest::Test
  def setup
    @directory = File.realpath(Dir.mktmpdir("ibex-lsp-symbols"))
    loader = Ibex::Frontend::SourceLoader.new
    @store = Ibex::LSP::DocumentStore.new(Ibex::LSP::Workspace.new(["file://#{@directory}"], loader), loader)
    write("shared.y", "fragment\ntoken EXTRA\nrule\nexpr_list: EXTRA\nend\n")
    write("other.y", "class Other\nrule\nexpr_other: A\nend\n")
    @store.open(uri("main.y"), 1, <<~GRAMMAR)
      class Main
      pragma extended
      token EXPORT "é"
      include "shared.y"
      rule
      start: expr_list wrap(EXPORT)
      wrap(item): item
      end
    GRAMMAR
  end

  def teardown
    FileUtils.remove_entry(@directory)
  end

  def test_symbols_of_the_open_grammar_and_its_included_files
    assert_equal [["EXPORT", 14, "main.y", 2, 6], ["EXTRA", 14, "shared.y", 1, 6], ["expr_list", 12, "shared.y", 3, 0],
                  ["start", 12, "main.y", 5, 0], ["wrap", 12, "main.y", 6, 0]], symbols("")
    @store.open(uri("other.y"), 1, File.read(File.join(@directory, "other.y")))
    assert_equal(%w[expr_list expr_other], symbols("expr_").map(&:first))
  end

  def test_the_query_matches_characters_in_order_without_case
    expected = { "EXP" => %w[EXPORT expr_list], "xt" => %w[EXPORT EXTRA expr_list], "elt" => %w[expr_list],
                 "tle" => [], "ss" => [], "." => [] }

    assert_equal(expected, expected.to_h { |query, _| [query, symbols(query).map(&:first)] })
  end

  def test_unsaved_and_closed_documents
    @store.open(uri("shared.y"), 1, "fragment\nrule\nexpr_list: B\nunsaved: B\nend\n")
    assert_equal [["unsaved", 12, "shared.y", 3, 0]], symbols("unsaved")
    @store.close(uri("shared.y"))
    assert_empty symbols("unsaved")
    @store.close(uri("main.y"))
    assert_empty symbols("")
  end

  private

  def symbols(query)
    Ibex::LSP::WorkspaceSymbols.new(@store).matching(query).map do |symbol|
      location = symbol.fetch("location")
      [symbol["name"], symbol["kind"], File.basename(location["uri"]), *location.dig("range", "start").values]
    end
  end

  def uri(name)
    "file://#{@directory}/#{name}"
  end

  def write(name, source)
    File.write(File.join(@directory, name), source)
  end
end
