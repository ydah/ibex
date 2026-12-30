# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/lsp"
require "stringio"
require "tmpdir"

class LSPQuickFixesTest < Minitest::Test
  FIXES = {
    "rule\ns: 'あ' exprs exprs\nexpr: X" => "rule\ns: 'あ' expr exprs\nexpr: X",
    "start sss\nrule\nss: X" => "start ss\nrule\nss: X",
    "tokens A\nrule\ns: A" => "token A\nrule\ns: A",
    "pragma extnded\nrule\ns: A" => "pragma extended\nrule\ns: A",
    "options no_result_vr\nrule\ns: A" => "options no_result_var\nrule\ns: A",
    "prechigh\nleft UMINUS\npreclow\nrule\ns: X = UMINS" => "prechigh\nleft UMINUS\npreclow\nrule\ns: X = UMINUS",
    "token NUMBER\nconvert\nNUMBR ':n'\nend\nrule\ns: NUMBER" =>
      "token NUMBER\nconvert\nNUMBER ':n'\nend\nrule\ns: NUMBER",
    "pragma extended\nrecover sync: SEMI SEMMI\nrule\ns: SEMI" =>
      "pragma extended\nrecover sync: SEMI SEMI\nrule\ns: SEMI",
    "pragma extended\ndisplay NUMBR \"NUMBR\"\nrule\ns: NUMBER" =>
      "pragma extended\ndisplay NUMBER \"NUMBR\"\nrule\ns: NUMBER"
  }.freeze

  def test_replaces_a_misspelled_name_with_the_suggested_one
    FIXES.each do |body, fixed|
      source = "class P\n#{body}\nend\n"
      action = code_actions(source).fetch(0)
      change = action.dig("edit", "documentChanges").fetch(0)

      assert_equal ["quickfix", true], action.values_at("kind", "isPreferred")
      assert_equal "Change to `#{change.dig('edits', 0, 'newText')}`", action["title"]
      assert_equal 1, change.dig("textDocument", "version")
      assert_equal "class P\n#{fixed}\nend\n", apply(source, change["edits"]), body
    end
  end

  def test_selects_the_extended_mode_in_a_grammar_that_needs_it
    ["class P\nrule\ns: A*\nend\n", "class A::B < C::D # c\n%param x\nrule\ns: A\nend\n",
     "class P rule s: (A | B) C end\n"].each do |source|
      actions = code_actions(source)
      fixed = apply(source, actions.fetch(0).dig("edit", "documentChanges", 0, "edits"))

      assert_equal ["Add `pragma extended`"], actions.map { |action| action["title"] }, source
      assert_equal source, fixed.sub("\npragma extended", ""), source
      assert Ibex::Frontend::Parser.new(fixed, file: "g.y").parse.extended, fixed
      assert_empty code_actions(fixed), fixed
      assert_empty(code_actions(source) { fixed }, source)
    end
  end

  def test_declares_the_terminal_of_a_lexer_rule
    fixes = {
      "class P\npragma extended\n  lexer\n    NUM /é/\n  end\nrule\ns: NUM\nend\n" =>
        "class P\npragma extended\n  token NUM\n  lexer\n    NUM /é/\n  end\nrule\ns: NUM\nend\n",
      "class P pragma extended lexer state S do NUM /a/ end end rule s: NUM end\n" =>
        "class P pragma extended token NUM\nlexer state S do NUM /a/ end end rule s: NUM end\n"
    }
    fixes.each do |source, fixed|
      actions = code_actions(source)
      titles = actions.map { |action| action["title"] }

      assert_equal ["Add `token NUM`"], titles
      assert_equal fixed, apply(source, actions.fetch(0).dig("edit", "documentChanges", 0, "edits"))
      assert_empty code_actions(fixed), fixed
    end
  end

  def test_replaces_a_misspelled_name_in_an_action
    ["NUM /é/ { 'é'; emit(:NUM); emit(:STRNG_END) }", "on /x/ { |s|\n  emit :STRNG_END, s\n }",
     "state S do\non /y/ { pop_state; emit :STRNG_END }\nend"].each do |rule|
      assert_action_fix(rule, "", "STRNG_END", "STRING_END")
    end
    states = "NUM /x/\nstate STRING do\nNUM /y/ { pop_state }\nend"
    assert_action_fix("on /é/ { skip; push_state :STRNG }\n#{states}", "", "STRNG", "STRING")
    assert_action_fix(states, "{ push_state :STRING; self.lexer_state = :STRNG }", "STRNG", "STRING")
  end

  def test_offers_nothing_without_a_suggestion_or_for_another_kind_or_an_old_diagnostic
    typo = "class P\nrule\ns: exprs\nexpr: X\nend\n"

    assert_empty code_actions("class P\nrule\ns: other\nend\n")
    assert_empty code_actions(typo, "only" => ["refactor"])
    assert_equal 1, code_actions(typo, "only" => ["quickfix"]).length
    assert_empty code_actions(typo) { "class P\n" }
    assert_empty code_actions(typo) { typo.sub("exprs", "expr") }
  end

  private

  def assert_action_fix(rules, action, name, replacement)
    source = "class P\npragma extended\ntoken NUM STRING_END\nlexer\n#{rules}\nend\n" \
             "rule\ns: NUM STRING_END #{action}\nend\n"
    titles = code_actions(source).map { |item| item["title"] }

    assert_equal ["Change to `#{replacement}`"], titles, source
    assert_equal source.sub(/#{name}\b/, replacement),
                 apply(source, code_actions(source).fetch(0).dig("edit", "documentChanges", 0, "edits"))
  end

  # Ask for the actions of the diagnostics that the server reports, after an optional edit of the document.
  def code_actions(source, context = {})
    diagnostics = session(source).find { |message| message["method"] == "textDocument/publishDiagnostics" }
                                 .dig("params", "diagnostics")
    current = block_given? ? yield : source
    params = { "context" => context.merge("diagnostics" => diagnostics),
               "range" => { "start" => { "line" => 0, "character" => 0 }, "end" => { "line" => 0, "character" => 0 } } }
    session(current, params).find { |message| message["id"] == 2 }.fetch("result")
  end

  def session(source, params = nil)
    Dir.mktmpdir("ibex-lsp-quick-fixes") do |directory|
      uri = "file://#{TestURI::PARSER.escape(File.join(directory, 'grammar.y'))}"
      document = { "uri" => uri, "languageId" => "ibex", "version" => 1, "text" => source }
      action = { "id" => 2, "method" => "textDocument/codeAction",
                 "params" => (params || { "context" => {} }).merge("textDocument" => { "uri" => uri }) }
      messages = [
        { "id" => 1, "method" => "initialize",
          "params" => { "rootUri" => "file://#{TestURI::PARSER.escape(directory)}" } },
        { "method" => "initialized" },
        { "method" => "textDocument/didOpen", "params" => { "textDocument" => document } },
        action, { "id" => 3, "method" => "shutdown" }, { "method" => "exit" }
      ]
      stdout = StringIO.new
      input = StringIO.new(messages.map { |message| frame(message) }.join)
      Ibex::LSP::Server.new(stdin: input, stdout: stdout, stderr: StringIO.new).run
      responses(stdout.string)
    end
  end

  def apply(source, edits)
    codec = Ibex::LSP::PositionCodec.new(source)
    edits.reduce(source) do |text, edit|
      start, finish = edit.fetch("range").values_at("start", "end").map { |position| codec.byte_offset(position) }
      text.byteslice(0, start) + edit.fetch("newText") + text.byteslice(finish..)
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
