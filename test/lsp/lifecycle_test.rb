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

    requests = Ibex::LSP::Server::REQUEST_METHODS.grep(%r{\AtextDocument/})
    assert_equal requests.sort, names.map { |name| "textDocument/#{name}" }.sort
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

  def session(methods)
    @directory ||= Dir.mktmpdir("ibex-lsp-lifecycle")
    uri = "file://#{File.realpath(@directory)}/grammar.y"
    File.write(File.join(@directory, "grammar.y"), "class P\nrule\ns: A\nend\n")
    params = { "rootUri" => File.dirname(uri), "textDocument" => { "uri" => uri } }
    messages = methods.each_with_index.map do |method, id|
      { "method" => method, "params" => params }.merge(REQUESTS.include?(method) ? { "id" => id } : {})
    end
    output = StringIO.new
    # A message after the exit has no reply.
    input = [*messages, { "method" => "exit" }, { "id" => 99, "method" => "shutdown" }].map { |message| frame(message) }
    status = Ibex::LSP::Server.new(stdin: StringIO.new(input.join), stdout: output, stderr: StringIO.new).run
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
