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
