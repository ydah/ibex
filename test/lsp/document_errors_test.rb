# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/lsp"
require "tmpdir"

# Every wrong document or root is an error in the parameters of the request.
class LSPDocumentErrorsTest < Minitest::Test
  SOURCE = "class P\nrule\ns: A\nend\n"
  LIMIT = Ibex::LSP::Limits::MAX_DOCUMENT_BYTES

  def test_a_wrong_document_is_rejected_and_changes_nothing
    in_workspace do |store, uri|
      assert_rejected("document is not open: #{uri}") { store.change(uri, 1, SOURCE) }
      assert_rejected("document is not open: #{uri}") { store.close(uri) }
      assert_rejected("document version must be a non-negative integer") { store.open(uri, -1, SOURCE) }
      assert_rejected("document text must be a string") { store.open(uri, 0, nil) }
      store.open(uri, 0, SOURCE)
      assert_rejected("document is already open: #{uri}") { store.open(uri, 1, "") }
      { [-1, SOURCE] => "document version must be a non-negative integer",
        ["1", SOURCE] => "document version must be a non-negative integer",
        [0, SOURCE] => "document version must increase monotonically",
        [1, nil] => "document text must be a string",
        [1, " " * (LIMIT + 1)] => "document exceeds #{LIMIT} bytes" }.each do |(version, text), message|
        assert_rejected(message) { store.change(uri, version, text) }
      end
      assert_rejected("document text must be a string") { store.save(uri, source: 1) }
      assert_equal [0, SOURCE], store.snapshot_for(store.workspace.path(uri)).values_at(:version, :source)
    end
  end

  def test_a_document_can_have_the_largest_size
    in_workspace do |store, uri|
      text = SOURCE + (" " * (LIMIT - SOURCE.bytesize))
      assert_equal [{ uri: uri, diagnostics: [], version: 1 }], store.open(uri, 1, text)
    end
  end

  def test_each_wrong_root_names_its_problem
    Dir.mktmpdir("ibex-lsp-roots") do |directory|
      root = File.realpath(directory)
      File.write(File.join(root, "file.y"), SOURCE)
      { [] => /\Ainitialize requires a workspace root\z/,
        ["file://#{root}/file.y"] => %r{\Aworkspace root is not a directory: file://.*/file\.y\z},
        ["file://#{root}/missing"] => /\Ainvalid workspace root "file:.*missing": No such file/,
        ["file://#{root}/%zz"] => /\Ainvalid workspace root /,
        ["https://localhost#{root}"] => /: only absolute local file URIs are supported\z/ }.each do |uris, message|
        assert_rejected(message) { Ibex::LSP::Workspace.new(uris, Ibex::Frontend::SourceLoader.new) }
      end
    end
  end

  def test_each_wrong_uri_names_its_problem
    in_workspace do |store, uri|
      { uri.sub("grammar", "%FF") => /: file URI path must be valid UTF-8\z/,
        uri.sub("grammar", "%00") => /: file URI must not percent-encode a path separator or NUL\z/,
        uri.sub("grammar", "../grammar") => /: file URI path must not contain parent traversal\z/,
        "file:///grammar.y" => %r{\Adocument is outside initialized workspace roots: file:///grammar\.y\z} }
        .each do |wrong, message|
        assert_rejected(message, wrong) { store.workspace.path(wrong) }
      end
    end
  end

  def test_an_error_of_the_file_system_names_the_uri
    skip "JRuby does not report a long name" if RUBY_ENGINE == "jruby"

    in_workspace do |store, uri|
      assert_rejected(/\Acannot resolve file URI /) { store.workspace.path(uri.sub("grammar", "a" * 300)) }
    end
  end

  private

  def in_workspace
    Dir.mktmpdir("ibex-lsp-errors") do |directory|
      root = File.realpath(directory)
      loader = Ibex::Frontend::SourceLoader.new
      store = Ibex::LSP::DocumentStore.new(Ibex::LSP::Workspace.new(["file://#{root}"], loader), loader)
      yield store, "file://#{root}/grammar.y"
    end
  end

  def assert_rejected(message, subject = message, &block)
    error = assert_raises(Ibex::LSP::ProtocolError, subject.inspect, &block)
    assert_equal(-32_602, error.code)
    text = error.message.delete_prefix("(lsp):1:1: ")
    message.is_a?(Regexp) ? assert_match(message, text) : assert_equal(message, text)
  end
end
