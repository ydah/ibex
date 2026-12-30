# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/lsp"
require "tmpdir"

class LSPActionValueHoverTest < Minitest::Test
  SOURCE = <<~GRAMMAR
    class P
    pragma extended
    token A
    rule
    s: 'é' list(A):x { f(val[1]) } (A | s)? # last
       = A { "é"; val[0] + val[ 2 ] + val[3] + val[-3] + val[4] + x.val[0] + x }
     | %empty { val[0] }
     | A* separated_list(A,
                         ',') { val[0] + val[1] }
    list(X): X { val[0] }
    end
    ---- inner
    val[0]
  GRAMMAR

  def test_each_read_shows_its_symbol
    expected = [
      "4:21 `val[1]` — `list(A):x`, value 2 of 2 in `s`",
      "5:14 `val[0]` — `'é'`, value 1 of 4 in `s`",
      "5:23 `val[ 2 ]` — the result of the action in line 5, value 3 of 4 in `s`",
      "5:34 `val[3]` — `(A | s)?`, value 4 of 4 in `s`",
      "5:43 `val[-3]` — `list(A):x`, value 2 of 4 in `s`",
      "8:28 `val[0]` — `A*`, value 1 of 2 in `s`",
      "8:37 `val[1]` — `separated_list(A,\n                     ',')`, value 2 of 2 in `s`",
      "9:13 `val[0]` — `X`, value 1 of 1 in `list`"
    ]

    assert_equal(expected, reads(SOURCE).filter_map do |line, character, length|
      result = hover(SOURCE, line, character + 1)
      next unless result

      range = { "start" => { "line" => line, "character" => character },
                "end" => { "line" => line, "character" => character + length } }
      assert_equal range, result.fetch("range")
      "#{line}:#{character} #{result.dig('contents', 'value')}"
    end)
  end

  def test_other_positions_have_no_value
    assert_nil hover(SOURCE, 4, 19)
    assert_nil hover(SOURCE, 4, 27)
    assert_nil hover(SOURCE.sub("| %empty", "| ( %empty"), 4, 22)
  end

  private

  def reads(source)
    source.lines.each_with_index.flat_map do |line, number|
      line.to_enum(:scan, /val\[[ \d-]+\]/).map do
        match = Regexp.last_match
        [number, match.begin(0), match[0].length]
      end
    end
  end

  def hover(source, line, character)
    Dir.mktmpdir("ibex-lsp-value") do |directory|
      path = File.join(File.realpath(directory), "main.y")
      loader = Ibex::Frontend::SourceLoader.new
      store = Ibex::LSP::DocumentStore.new(Ibex::LSP::Workspace.new(["file://#{File.dirname(path)}"], loader), loader)
      store.open("file://#{path}", 1, source)
      Ibex::LSP::ActionValueHover.new(store, path).hover({ "line" => line, "character" => character })
    end
  end
end
