# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/lsp"
require "tmpdir"

class LSPNamedReferencesTest < Minitest::Test
  SOURCE = <<~'GRAMMAR'
    class P
    pragma extended
    token NUM
    rule
    s: NUM:a { "é"; result = a } ','? NUM?:b {
         # a in a comment is not the value
         result = ["#{a} a", (b || 9) / 2, [1].map { |x| x + a }, { a: b }, :a, 6.then { b /2 }]
       }
     | '-' NUM:a { result = a }
     | '+' NUM:c { result = { c: } }
    end
  GRAMMAR
  FIRST = [[4, 7], [4, 25], [6, 18], [6, 57]].freeze

  def test_a_name_is_connected_to_the_actions_of_its_alternative
    with_index do |index, path|
      FIRST.each do |line, character|
        place = { "line" => line, "character" => character }
        assert_equal [FIRST.first], places(index.definition(path, place))
        assert_equal FIRST, places(index.references(path, place, include_declaration: true))
        assert_equal FIRST, places(index.highlights(path, place))
      end
      assert_equal "`b` — `val[3]` in the actions of this alternative",
                   index.hover(path, { "line" => 6, "character" => 26 }).dig("contents", "value")
      [[5, 7], [6, 21], [6, 64], [6, 73]].each do |line, character|
        assert_empty index.references(path, { "line" => line, "character" => character }), [line, character].inspect
      end
    end
  end

  def test_a_renamed_value_gives_the_same_result
    with_index do |index, path|
      edits = index.rename(path, { "line" => 6, "character" => 57 }, "first").dig("documentChanges", 0, "edits")
      renamed = apply(edits)

      assert_equal 4, edits.length
      assert_includes renamed, "'-' NUM:a { result = a }"
      assert_equal ["1 a", 1, [2], { a: 2 }, :a, 1], parse(SOURCE)
      assert_equal parse(SOURCE), parse(renamed)
    end
  end

  def test_rejected_names
    with_index do |index, path|
      { "b" => "collides", "x" => "collides", "if" => "local variable", "val" => "local variable",
        "First" => "local variable" }.each do |name, message|
        assert_match message, rename_error(index, path, 4, 7, name), name
      end
      assert_match "an action uses the short form c:", rename_error(index, path, 9, 11, "other")
    end
  end

  private

  def with_index
    Dir.mktmpdir("ibex-lsp-names") do |directory|
      root = File.realpath(directory)
      loader = Ibex::Frontend::SourceLoader.new
      store = Ibex::LSP::DocumentStore.new(Ibex::LSP::Workspace.new(["file://#{root}"], loader), loader)
      store.open("file://#{root}/grammar.y", 1, SOURCE)
      yield Ibex::LSP::SymbolIndex.new(store, File.join(root, "grammar.y")), File.join(root, "grammar.y")
    end
  end

  def places(entries) = entries.map { |entry| entry.fetch("range").fetch("start").values }.sort

  def rename_error(index, path, line, character, name)
    position = { "line" => line, "character" => character }
    assert_raises(Ibex::LSP::ProtocolError) { index.rename(path, position, name) }.message
  end

  # All characters of the source take one UTF-16 unit.
  def apply(edits)
    lines = SOURCE.lines
    edits.reverse_each do |edit|
      first, last = edit.fetch("range").values_at("start", "end")
      lines.fetch(first.fetch("line"))[first.fetch("character")...last.fetch("character")] = edit.fetch("newText")
    end
    lines.join
  end

  def parse(source)
    source = source.lines.grep_v(/\{ c: \}/).join
    grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "grammar.y").parse).normalize
    container = Module.new
    container.module_eval(Ibex::Codegen::Ruby.new(Ibex::LALR::Builder.new(grammar).build).generate, "names.rb")
    tokens = [[:NUM, 1], [",", ","], [:NUM, 2], nil]
    parser = container.const_get(:P).new
    parser.define_singleton_method(:next_token) { tokens.shift }
    parser.do_parse
  end
end
