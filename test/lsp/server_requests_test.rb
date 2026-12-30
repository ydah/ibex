# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../support/json_corruptions"
require "ibex/lsp"
require "stringio"
require "tmpdir"

# Sends each message with one wrong place. The server must name the problem and keep running.
class LSPServerRequestsTest < Minitest::Test
  SOURCE = "class P\ntoken A B\nrule\ns: A t | B\nt: A\nend\n"
  POSITION = { "line" => 3, "character" => 5 }.freeze
  CONTEXTS = {
    "references" => { "includeDeclaration" => true },
    "codeAction" => { "only" => ["quickfix"], "diagnostics" => [{ "range" => {}, "message" => "m", "data" => {} }] }
  }.freeze

  def test_requests
    %w[definition references prepareRename rename hover completion documentHighlight documentSymbol foldingRange
       semanticTokens/full formatting codeAction].each do |name|
      params = { "textDocument" => { "uri" => :uri }, "position" => POSITION, "newName" => "other",
                 "context" => CONTEXTS[name] }.compact
      check("textDocument/#{name}", params) do |method, value|
        replies, = session([open_message, { "id" => 2, "method" => method, "params" => value }])
        replies.find { |reply| reply["id"] == 2 }.then { |reply| reply["error"]&.values_at("code", "message") }
      end
      replies, errors = session([open_message, { "method" => "textDocument/#{name}", "params" => {} }])
      assert_equal([1, nil, 9], replies.map { |reply| reply["id"] })
      assert_equal "(lsp):1:1: textDocument/#{name} must be a request\n", errors
    end
  end

  def test_a_workspace_symbol_request_needs_a_query
    request = { "id" => 2, "method" => "workspace/symbol" }
    replies, = session([open_message, request.merge("params" => { "query" => "T" }),
                        *[{}, { "query" => 1 }, []].map { |params| request.merge("params" => params) }])
    replies = replies.select { |reply| reply["id"] == 2 }

    assert_equal([["t"]], replies.filter_map { |reply| reply["result"]&.map { |symbol| symbol["name"] } })
    assert_equal(["query must be a string", "query must be a string", "params must be an object"],
                 replies.filter_map { |reply| reply.dig("error", "message")&.delete_prefix("(lsp):1:1: ") })
  end

  def test_notifications
    document = { "uri" => :uri, "version" => 2, "text" => SOURCE }
    changed = { "textDocument" => document.slice("uri", "version"), "contentChanges" => [{ "text" => SOURCE }] }
    { "didOpen" => [{ "textDocument" => document }, []],
      "didChange" => [changed, [open_message]],
      "didSave" => [{ "textDocument" => document.slice("uri"), "text" => SOURCE }, [open_message]],
      "didClose" => [{ "textDocument" => document.slice("uri") }, [open_message]] }.each do |name, (params, before)|
      check("textDocument/#{name}", params) do |method, value|
        _, errors = session([*before, { "method" => method, "params" => value }])
        [-32_602, errors] unless errors.empty?
      end
    end
  end

  def test_each_change_of_a_document_sends_its_diagnostics
    broken = SOURCE.sub("B\nt", "}\nt")
    messages = [open_message, change_message(2, broken), change_message(3, SOURCE), document_message("didSave", broken),
                document_message("didSave"), document_message("didClose")]
    replies, errors = session(messages)

    sent = replies.filter_map { |reply| reply["params"]&.values_at("version", "diagnostics") }
    counts = sent.map { |version, diagnostics| [version, diagnostics.length] }
    assert_equal [[1, 0], [2, 1], [3, 0], [3, 1], [3, 1], [nil, 0]], counts
    assert_empty errors
    assert_equal "(lsp):1:1: saved document text must be a string\n",
                 session([open_message, document_message("didSave", 1)]).last
  end

  def test_a_closed_document_is_not_formatted
    formatting = document_message("formatting").merge("id" => 2)
    replies, errors = session([open_message, formatting, document_message("didClose"), formatting])

    assert_equal([1, 0], replies.select { |reply| reply["id"] == 2 }.map { |reply| reply["result"].length })
    assert_empty errors
  end

  def test_a_document_message_needs_a_running_server
    messages = [open_message, change_message(2, SOURCE), document_message("didSave"), document_message("didClose")]
    messages.each do |message|
      replies, errors = session([open_message], [message])
      assert_equal([1, nil, 9], replies.map { |reply| reply["id"] })
      assert_equal "(lsp):1:1: request is invalid in shutdown server state\n", errors
    end
  end

  private

  # Yields the message with every change and expects an error for each change of a required member.
  def check(method, params)
    assert_nil yield(method, params), method
    accepted = 0
    valid = { "params" => JSON.parse(JSON.generate(params)) }
    Ibex::TestSupport::JSONCorruptions.each(valid) do |place, change, document|
      code, message = yield(method, document["params"])
      code ? assert_equal(-32_602, code, "#{method} #{place} #{change}: #{message}") : accepted += 1
      refute_match(/internal error|undefined method/, message.to_s)
      required = place.match?(/\Aparams(?:\.textDocument(?:\.uri)?)?\z/) && change != "(extra key)"
      assert code, "#{method} accepts #{place} #{change}" if required
    end
    assert_operator accepted, :>, 0
  end

  def open_message
    { "method" => "textDocument/didOpen",
      "params" => { "textDocument" => { "uri" => :uri, "version" => 1, "text" => SOURCE } } }
  end

  def change_message(version, text)
    document = { "uri" => :uri, "version" => version }
    { "method" => "textDocument/didChange",
      "params" => { "textDocument" => document, "contentChanges" => [{ "text" => text }] } }
  end

  def document_message(name, text = nil)
    { "method" => "textDocument/#{name}", "params" => { "textDocument" => { "uri" => :uri }, "text" => text }.compact }
  end

  def session(messages, after_shutdown = [])
    Dir.mktmpdir("ibex-lsp-requests") do |directory|
      root = "file://#{File.realpath(directory)}"
      input = [{ "id" => 1, "method" => "initialize", "params" => { "rootUri" => root } },
               { "method" => "initialized" }, *messages, { "id" => 9, "method" => "shutdown" },
               *after_shutdown, { "method" => "exit" }]
      output = StringIO.new
      errors = StringIO.new
      frames = input.map { |message| frame({ "jsonrpc" => "2.0" }.merge(message), "#{root}/grammar.y") }
      assert_equal 0, Ibex::LSP::Server.new(stdin: StringIO.new(frames.join), stdout: output, stderr: errors).run
      [output.string.split(/Content-Length: \d+\r\n\r\n/).drop(1).map { |body| JSON.parse(body) }, errors.string]
    end
  end

  def frame(message, uri)
    body = JSON.generate(message).gsub(/"uri":"(?:uri|:uri)"/) { "\"uri\":#{JSON.generate(uri)}" }
    "Content-Length: #{body.bytesize}\r\n\r\n#{body}"
  end
end
