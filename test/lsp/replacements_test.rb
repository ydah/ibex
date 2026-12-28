# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/lsp"
require "tmpdir"

# A rename is offered only if the new texts, the open documents, and the files still make valid grammars.
class LSPReplacementsTest < Minitest::Test
  FRAGMENT = "fragment\nrule\npart: TOKEN\nend\n"
  ROOT = "class P\npragma extended\nrule\nstart: TOKEN\nend\n"
  INCLUDING = "class P\npragma extended\ninclude \"part.y\"\nrule\nstart: part\nend\n"
  BROKEN = "class P\nrule\nstart: (\nend\n"
  # The files, the open documents, the replacements, and whether these are valid.
  CASES = [
    [{ "root.y" => INCLUDING, "part.y" => FRAGMENT }, { "root.y" => INCLUDING },
     { {} => true, { "part.y" => FRAGMENT } => true, { "part.y" => ROOT } => false, { "part.y" => BROKEN } => false,
       { "root.y" => BROKEN } => false, { "root.y" => ROOT, "part.y" => ROOT } => true }],
    [{ "root.y" => ROOT, "part.y" => FRAGMENT }, { "root.y" => INCLUDING }, { { "part.y" => ROOT } => false }],
    [{ "root.y" => INCLUDING, "part.y" => FRAGMENT }, { "root.y" => ROOT }, { { "part.y" => ROOT } => true }],
    [{ "root.y" => INCLUDING, "part.y" => FRAGMENT }, { "root.y" => INCLUDING, "part.y" => ROOT },
     { { "root.y" => INCLUDING } => false }],
    [{ "root.y" => INCLUDING }, { "root.y" => INCLUDING }, { { "root.y" => INCLUDING } => false }]
  ].freeze

  def test_replacements_are_checked_with_the_open_documents_and_the_files
    CASES.each do |files, open, replacements|
      in_store(files) do |store, directory|
        open.each { |name, source| store.open("file://#{directory}/#{name}", 1, source) }
        before = open.keys.map { |name| store.snapshot_for("#{directory}/#{name}") }
        replacements.each do |texts, expected|
          paths = texts.transform_keys { |name| "#{directory}/#{name}" }
          assert_equal expected, store.valid_replacements?(paths), [files, open, texts].inspect
        end
        assert_equal(before, open.keys.map { |name| store.snapshot_for("#{directory}/#{name}") })
      end
    end
  end

  private

  def in_store(files)
    Dir.mktmpdir("ibex-lsp-replacements") do |directory|
      directory = File.realpath(directory)
      files.each { |name, source| File.binwrite("#{directory}/#{name}", source) }
      loader = Ibex::Frontend::SourceLoader.new
      workspace = Ibex::LSP::Workspace.new(["file://#{directory}"], loader)
      yield Ibex::LSP::DocumentStore.new(workspace, loader), directory
    end
  end
end
