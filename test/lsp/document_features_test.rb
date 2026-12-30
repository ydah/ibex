# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/lsp"
require "stringio"
require "tmpdir"

class LSPDocumentFeaturesTest < Minitest::Test
  SOURCE = <<~GRAMMAR
    class P
    pragma extended
    token A "a"
    display A "letter"
    rule
    start: item A
        | A { "😀" }
        ;
    %inline item: A
    end
    ---- footer
    # item
  GRAMMAR

  def test_document_symbols_cover_each_rule
    symbols = request("textDocument/documentSymbol", SOURCE)
    outline = symbols.map { |symbol| [symbol["name"], symbol["detail"], symbol["kind"]] }

    assert_equal [["A", "letter", 14], ["start", nil, 12], ["item", "%inline item", 12]], outline
    assert_equal lines(5..7, 0, 5), symbols.fetch(1).fetch("range")
    assert_equal lines(5..5, 0, 5), symbols.fetch(1).fetch("selectionRange")
    assert_equal lines(8..8, 8, 15), symbols.fetch(2).fetch("range")
  end

  def test_highlights_mark_the_definition_and_references
    highlights = request("textDocument/documentHighlight", SOURCE, "position" => { "line" => 5, "character" => 7 })

    marks = highlights.map { |entry| [entry.dig("range", "start", "line"), entry["kind"]] }

    assert_equal [[8, 3], [5, 2]], marks
    assert_empty request("textDocument/documentHighlight", SOURCE, "position" => { "line" => 11, "character" => 2 })
  end

  def test_folding_ranges_cover_rules_actions_comments_and_user_code
    source = <<~GRAMMAR
      class P
      /* first
         last */
      token A B
      rule
      # about start
      start: A { result = 1 }
           | B {
               result = [
                 2
               ]
             }
           | item A { result =
               3 }
           ;
      item: A {
        4
      }
      other: B
      end

      ---- header
      require "x"

      ---- inner
      def one = 1

      ---- footer

    GRAMMAR
    ranges = request("textDocument/foldingRange", source).map do |range|
      range.values_at("startLine", "endLine", "kind")
    end

    assert_equal [[1, 2, "comment"], [6, 14, nil], [7, 10, nil], [15, 17, nil], [21, 22, nil], [24, 25, nil]], ranges
  end

  def test_folding_ranges_are_empty_for_a_broken_grammar
    assert_empty request("textDocument/foldingRange", "class P\nrule\nstart: (\nend\n")
  end

  def test_formatting_matches_the_formatter
    source = "class  P\nrule\nstart: A # 😀\nend"
    edits = request("textDocument/formatting", source, "options" => { "tabSize" => 2, "insertSpaces" => true })

    assert_equal(
      [{ "range" => { "start" => { "line" => 0, "character" => 0 }, "end" => { "line" => 3, "character" => 3 } },
         "newText" => Ibex::Frontend::Formatter.format(source, mode: :extended) }],
      edits
    )
    assert_empty request("textDocument/formatting", edits.first.fetch("newText"))
    assert_empty request("textDocument/formatting", "class P\nrule\nstart: (\nend\n")
  end

  def test_formatting_accepts_indented_compatible_rules
    source = "class P\nrule\n  start: item { result = 1 }\n\n  item: A\nend\n"
    edits = request("textDocument/formatting", source)

    assert_equal Ibex::Frontend::Formatter.format(source), edits.first.fetch("newText")
  end

  private

  def lines(rows, first, last)
    { "start" => { "line" => rows.first, "character" => first }, "end" => { "line" => rows.last, "character" => last } }
  end

  def request(method, source, params = {})
    Dir.mktmpdir("ibex-lsp-features") do |directory|
      uri = "file://#{File.realpath(directory)}/grammar.y"
      document = { "uri" => uri, "version" => 1, "languageId" => "ibex", "text" => source }
      input = [
        { "id" => 1, "method" => "initialize", "params" => { "rootUri" => "file://#{File.realpath(directory)}" } },
        { "method" => "initialized" },
        { "method" => "textDocument/didOpen", "params" => { "textDocument" => document } },
        { "id" => 2, "method" => method, "params" => params.merge("textDocument" => { "uri" => uri }) },
        { "id" => 3, "method" => "shutdown" },
        { "method" => "exit" }
      ].map { |message| frame(message) }.join
      stdout = StringIO.new
      Ibex::LSP::Server.new(stdin: StringIO.new(input), stdout: stdout, stderr: StringIO.new).run
      responses(stdout.string).find { |message| message["id"] == 2 }.fetch("result")
    end
  end

  def frame(message)
    body = JSON.generate({ "jsonrpc" => "2.0" }.merge(message))
    "Content-Length: #{body.bytesize}\r\n\r\n#{body}"
  end

  def responses(content)
    transport = Ibex::LSP::Transport.new(StringIO.new(content), StringIO.new)
    messages = []
    while (message = transport.read_message)
      messages << message
    end
    messages
  end
end
