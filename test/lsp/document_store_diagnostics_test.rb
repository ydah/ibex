# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/lsp"
require "fileutils"
require "tmpdir"

class LSPDocumentStoreDiagnosticsTest < Minitest::Test
  def test_shared_fragment_diagnostics_survive_closing_one_root
    with_store do |store, directory|
      shared, first, second = write_shared_closure(directory)
      store.open(file_uri(first), 1, File.binread(first))
      store.open(file_uri(second), 1, File.binread(second))
      shared_uri = store.workspace.uri(store.workspace.path(file_uri(shared)))

      publications = store.close(file_uri(first))

      assert_diagnostic_count(publications, shared_uri, 1)
    end
  end

  def test_shared_fragment_diagnostics_survive_other_root_refresh_and_qualification_loss
    with_store do |store, directory|
      shared, first, second = write_shared_closure(directory)
      store.open(file_uri(first), 1, File.binread(first))
      store.open(file_uri(second), 1, File.binread(second))
      shared_uri = store.workspace.uri(store.workspace.path(file_uri(shared)))

      refreshed = store.change(file_uri(first), 2, valid_root)
      assert_diagnostic_count(refreshed, shared_uri, 1)

      store.change(file_uri(first), 3, included_root)
      disqualified = store.change(file_uri(first), 4, valid_fragment)
      assert_diagnostic_count(disqualified, shared_uri, 1)
    end
  end

  def test_a_missing_include_is_reported_once_and_at_the_include
    with_store do |store, directory|
      ["missing.y", "x:7:8: missing.y"].each do |name|
        source = "class A\npragma extended\ninclude \"#{name}\"\nrule\nstart: T\nend\n"
        root = write(directory, "root.y", source)
        found = store.open(file_uri(root), 1, source).flat_map { |publication| publication.fetch(:diagnostics) }

        assert_equal(["include file does not exist: #{name.inspect}"], found.map { |entry| entry.fetch("message") })
        assert_equal({ "line" => 2, "character" => 0 }, found.first.dig("range", "start"))
        store.close(file_uri(root))
      end
    end
  end

  def test_an_include_that_cannot_be_read_is_reported_once
    { nil => 'include path is not a file: "shared.y"',
      "fragment\nrule\nx: T # \xE9\nend\n" => "input must be valid UTF-8" }.each do |content, message|
      with_store do |store, directory|
        content ? write(directory, "shared.y", content) : FileUtils.mkdir(File.join(directory, "shared.y"))
        source = "class A\npragma extended\ninclude \"shared.y\"\nrule\nstart: T\nend\n"
        root = write(directory, "root.y", source)
        found = store.open(file_uri(root), 1, source).flat_map { |publication| publication.fetch(:diagnostics) }

        assert_equal([[2, message]],
                     found.map { |entry| [entry.dig("range", "start", "line"), entry.fetch("message")] })
      end
    end
  end

  private

  def with_store
    Dir.mktmpdir("ibex-lsp-diagnostics") do |directory|
      loader = Ibex::Frontend::SourceLoader.new
      workspace = Ibex::LSP::Workspace.new([file_uri(directory)], loader)
      yield Ibex::LSP::DocumentStore.new(workspace, loader), directory
    end
  end

  def write_shared_closure(directory)
    shared = write(directory, "shared.y", "fragment\nrule\nhelper: (\nend\n")
    first = write(directory, "first.y", included_root)
    second = write(directory, "second.y", included_root)
    [shared, first, second]
  end

  def write(directory, relative, source)
    path = File.join(directory, relative)
    FileUtils.mkdir_p(File.dirname(path))
    File.binwrite(path, source)
    path
  end

  def file_uri(path)
    "file://#{TestURI::PARSER.escape(path)}"
  end

  def included_root
    "class P\ninclude \"shared.y\"\nrule\nstart: helper\nend\n"
  end

  def valid_root
    "class P\nrule\nstart: TOKEN\nend\n"
  end

  def valid_fragment
    "fragment\nrule\nstandalone: TOKEN\nend\n"
  end

  def assert_diagnostic_count(publications, uri, count)
    publication = publications.reverse.find { |entry| entry.fetch(:uri) == uri }
    refute_nil publication
    assert_equal count, publication.fetch(:diagnostics).length
  end
end
