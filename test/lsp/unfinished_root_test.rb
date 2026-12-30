# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/lsp"
require "tmpdir"

# A grammar with a syntax error keeps the names of the files that it includes.
class LSPUnfinishedRootTest < Minitest::Test
  HEADER = "class P\npragma extended\ninclude \"first.y\"\nimport \"second.y\"\n"
  RULES = "rule\nstart: first | (\nend\n"

  def setup
    @directory = File.realpath(Dir.mktmpdir("ibex-lsp-unfinished"))
    loader = Ibex::Frontend::SourceLoader.new
    @store = Ibex::LSP::DocumentStore.new(Ibex::LSP::Workspace.new(["file://#{@directory}"], loader), loader)
    @root, @first, @second = %w[root first second].map { |name| File.join(@directory, "#{name}.y") }
    [@first, @second].each do |path|
      File.write(path, "fragment\nrule\n#{File.basename(path, '.y')}: TOKEN\nend\n")
    end
    @store.open("file://#{@root}", 1, HEADER + RULES)
  end

  def teardown
    FileUtils.remove_entry(@directory)
  end

  def test_the_included_files_stay_connected
    assert_equal [@root, @first, @second], @store.files_for(@root)
    assert_equal [@root], @store.roots_for(@second)
    items = Ibex::LSP::SymbolCompletion.new(@store, @root).items({ "line" => 5, "character" => 8 })
    labels = items.map { |item| item["label"] }

    assert_equal %w[start first second TOKEN], labels
  end

  def test_the_names_of_the_grammar_stay_in_the_index
    rules = "token NUM\nrule\nstart: list(NUM)\n  | first = NUM (\n%inline list(x): x\n  | second x\nend\n"
    @store.change("file://#{@root}", 2, HEADER + rules)
    index = Ibex::LSP::SymbolIndex.new(@store, @root)

    outline = index.document_symbols(@root).map { |symbol| symbol.values_at("name", "detail") }
    assert_equal [["NUM", nil], ["start", nil], ["list", "%inline list(x)"]], outline
    assert_equal([[6, 7], [8, 9]], index.folding_ranges(@root).map(&:values))
    found = [[4, 6], [6, 7], [7, 4], [8, 17]].map do |line, character|
      position = { "line" => line, "character" => character }
      [index.definition(@root, position).map { |place| place.dig("range", "start").values },
       index.references(@root, position).length]
    end
    assert_equal [[[[4, 6]], 2], [[[8, 8]], 1], [[[2, 0]], 1], [[[8, 13]], 2]], found
    assert_equal({ "start" => 12, "list" => 12, "first" => 12, "second" => 12, "NUM" => 14 },
                 Ibex::LSP::WorkspaceSymbols.new(@store).matching("").to_h { |entry| entry.values_at("name", "kind") })
  end

  def test_an_invalid_include_is_ignored
    invalid = "include 'x.y'\ninclude \"../x.y\"\ninclude \"\\u{\"\ninclude\n"
    @store.change("file://#{@root}", 2, HEADER + invalid + RULES)

    assert_equal [@root, @first, @second], @store.files_for(@root)
  end

  def test_a_rename_in_an_included_file_is_rejected
    index = Ibex::LSP::SymbolIndex.new(@store, @first)
    error = assert_raises(Ibex::LSP::ProtocolError) do
      index.rename(@first, { "line" => 2, "character" => 1 }, "other")
    end

    assert_includes error.message, "rename would make the affected grammar closure invalid"
  end
end
