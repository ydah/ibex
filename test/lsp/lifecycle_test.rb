# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/lsp"
require "json"
require "stringio"
require "tmpdir"

class LSPLifecycleTest < Minitest::Test
  METHODS = %w[initialize initialized textDocument/documentSymbol shutdown].freeze
  REQUESTS = (METHODS - ["initialized"]).freeze
  # The next state of each accepted message. Every other message is an error.
  TRANSITIONS = {
    uninitialized: { "initialize" => :initialized },
    initialized: { "initialized" => :running, "shutdown" => :shutdown },
    running: { "textDocument/documentSymbol" => :running, "shutdown" => :shutdown },
    shutdown: {}
  }.freeze

  def test_every_short_sequence_of_messages
    (0..4).flat_map { |length| METHODS.repeated_permutation(length).to_a }.each do |methods|
      expected, state = expected_codes(methods)
      status, replies = session(methods)

      assert_equal expected, replies.map { |reply| [reply["id"], reply.dig("error", "code")] }, methods.inspect
      assert_equal state == :shutdown ? 0 : 1, status, methods.inspect
    end
  end

  def test_each_capability_has_its_request
    capabilities = session(["initialize"]).last.first.dig("result", "capabilities")
    providers = capabilities.select { |name, value| name.end_with?("Provider") && value }.keys
    names = providers.map { |name| name.delete_suffix("Provider").sub("documentFormatting", "formatting") }
    names << "prepareRename" if capabilities.dig("renameProvider", "prepareProvider")

    requests = Ibex::LSP::Server::REQUEST_METHODS.grep(%r{/})
    special = { "workspaceSymbol" => "workspace/symbol", "semanticTokens" => "textDocument/semanticTokens/full" }
    methods = names.map { |name| special.fetch(name, "textDocument/#{name}") }
    assert_equal requests.sort, methods.sort
  end

  def test_an_internal_error_ends_only_its_own_message
    failing = Class.new(Ibex::LSP::Server) do
      def dispatch(method, params)
        raise "broken" if %w[textDocument/documentSymbol textDocument/didOpen].include?(method)

        super
      end
    end
    errors = StringIO.new
    methods = %w[initialize initialized textDocument/documentSymbol textDocument/didOpen shutdown]
    status, replies = session(methods, server: failing, stderr: errors)

    assert_equal 0, status
    codes = replies.map { |reply| [reply["id"], reply.dig("error", "code")] }
    assert_equal [[0, nil], [2, -32_603], [4, nil]], codes
    assert_includes replies.fetch(1).dig("error", "message"), "internal error: broken"
    assert_equal "(lsp):1:1: internal error: broken\n", errors.string
  end

  def test_a_notification_cannot_have_an_id
    output = replies_to([{ "id" => 1, "method" => "initialized" }, { "id" => 1.5, "method" => "shutdown" },
                         { "id" => 2, "method" => 3 }])

    assert_equal([[1, -32_600], [nil, -32_600], [2, -32_600]],
                 output.last.map { |reply| [reply["id"], reply.dig("error", "code")] })
  end

  private

  def expected_codes(methods)
    state = :uninitialized
    codes = methods.each_with_index.map do |method, id|
      following = TRANSITIONS.fetch(state)[method]
      code = (state == :uninitialized ? -32_002 : -32_600) unless following
      state = following || state
      [id, code] if REQUESTS.include?(method)
    end
    [codes.compact, state]
  end

  def session(methods, **options)
    @directory ||= Dir.mktmpdir("ibex-lsp-lifecycle")
    root = "file://#{File.realpath(@directory)}"
    File.write(File.join(@directory, "grammar.y"), "class P\nrule\ns: A\nend\n")
    params = { "rootUri" => root, "textDocument" => { "uri" => "#{root}/grammar.y" } }
    messages = methods.each_with_index.map do |method, id|
      { "method" => method, "params" => params }.merge(REQUESTS.include?(method) ? { "id" => id } : {})
    end
    replies_to(messages, **options)
  end

  def replies_to(messages, server: Ibex::LSP::Server, stderr: StringIO.new)
    output = StringIO.new
    # A message after the exit has no reply.
    input = [*messages, { "method" => "exit" }, { "id" => 99, "method" => "shutdown" }].map { |message| frame(message) }
    status = server.new(stdin: StringIO.new(input.join), stdout: output, stderr: stderr).run
    [status, output.string.split(/Content-Length: \d+\r\n\r\n/).drop(1).map { |body| JSON.parse(body) }]
  end

  def frame(message)
    body = JSON.generate({ "jsonrpc" => "2.0" }.merge(message))
    "Content-Length: #{body.bytesize}\r\n\r\n#{body}"
  end

  def teardown
    FileUtils.remove_entry(@directory) if @directory
  end
end
