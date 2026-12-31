# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/lsp"
require "tmpdir"

class LSPLexerStatesTest < Minitest::Test
  SOURCE = <<~'GRAMMAR'
    class P
    pragma extended
    token STR NUM Q
    lexer
      on '"' { "é"; push_state :STR; emit :Q }
      NUM /\d+/ { push_state(:STR) if false; emit :NUM }
      state STR do
        on '"' { pop_state; emit :Q }
        STR /[^"]+/
      end
    end
    rule
    s: NUM | Q STR Q { self.lexer_state = :INITIAL if lexer_state == :STR; result = val[1] }
    end
    ---- inner
    def quoted? = lexer_state != :STR
    def quote = self.lexer_state = :STR
  GRAMMAR

  def test_a_state_and_the_code_that_names_it_are_connected
    with_index do |index, path|
      places = positions(":STR", offset: 1) + positions("state STR do", offset: 6)
      locations = ->(entries) { entries.map { |entry| entry.fetch("range").fetch("start") }.sort_by(&:values) }

      places.each do |place|
        assert_equal positions("state STR do", offset: 6), locations.call(index.definition(path, place))
        assert_equal places.sort_by(&:values), locations.call(index.references(path, place, include_declaration: true))
        assert_equal places.sort_by(&:values), locations.call(index.highlights(path, place))
        assert_equal "`STR` — lexer state", index.hover(path, place).dig("contents", "value")
      end
    end
  end

  def test_renaming_a_state_keeps_the_terminal_with_the_same_name
    with_index do |index, path|
      place = positions("state STR do", offset: 6).fetch(0)
      edits = index.rename(path, place, "TEXT").fetch("documentChanges").fetch(0).fetch("edits")
      renamed = apply(edits)

      assert_equal SOURCE.gsub(/(?<=state |:)STR/, "TEXT"), renamed
      container = Module.new
      container.module_eval(generate(renamed), "renamed.rb")
      assert_equal "ab", container.const_get(:P).new.parse('"ab"')
      assert_match(/collides with existing symbol INITIAL/, rename_error(index, path, place, "INITIAL"))
    end
  end

  def test_a_state_that_other_code_may_name_is_not_renamed
    with_index("#{SOURCE}def kind\n  case lexer_state\n  when :STR then 1\n  end\nend\n") do |index, path|
      place = positions("state STR do", offset: 6).fetch(0)

      assert_equal "(lsp):1:1: rename the lexer state by hand; grammar.y:20 may use :STR for something else",
                   rename_error(index, path, place, "TEXT")
    end
  end

  private

  def with_index(source = SOURCE)
    Dir.mktmpdir("ibex-lsp-states") do |directory|
      root = File.realpath(directory)
      loader = Ibex::Frontend::SourceLoader.new
      store = Ibex::LSP::DocumentStore.new(Ibex::LSP::Workspace.new(["file://#{root}"], loader), loader)
      store.open("file://#{root}/grammar.y", 1, source)
      yield Ibex::LSP::SymbolIndex.new(store, File.join(root, "grammar.y")), File.join(root, "grammar.y")
    end
  end

  # All characters of the source take one UTF-16 unit.
  def positions(text, offset:)
    SOURCE.lines.each_with_index.flat_map do |line, number|
      starts = line.length.times.select { |column| line[column..].match?(/\A#{text}\b/) }
      starts.map { |column| { "line" => number, "character" => column + offset } }
    end
  end

  def rename_error(index, path, place, name)
    assert_raises(Ibex::LSP::ProtocolError) { index.rename(path, place, name) }.message
  end

  def apply(edits)
    lines = SOURCE.lines
    edits.reverse_each do |edit|
      first, last = edit.fetch("range").values_at("start", "end")
      lines.fetch(first.fetch("line"))[first.fetch("character")...last.fetch("character")] = edit.fetch("newText")
    end
    lines.join
  end

  def generate(source)
    grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "grammar.y").parse).normalize
    Ibex::Codegen::Ruby.new(Ibex::LALR::Builder.new(grammar).build).generate
  end
end
