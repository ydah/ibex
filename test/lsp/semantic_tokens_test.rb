# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/lsp"
require "tmpdir"

class LSPSemanticTokensTest < Minitest::Test
  HEADER = <<~GRAMMAR
    class A::P < Base # é😀
    pragma extended
    /* two
       lines */
    include "shared.y"
    token NUM
    prechigh
      left '*' UMINUS
    preclow
    lexer
      state S do
        ID /a/ { 1 }
      end
    end
    options no_result_var
    start expr
    recover sync: ';' NUM
    expect 0
    rule
  GRAMMAR
  RULES = <<~GRAMMAR
    /* é😀 */ expr(x): expr:left NUM x:right { NUM } @node Add(left, right)
      | shared = UMINUS
      | separated_list(NUM, ',')
    %inline other: %empty
    end
    ---- inner
    NUM
  GRAMMAR
  EXPECTED_HEADER = <<~TOKENS
    class:keyword A:class P:class Base:class #\u00a0é😀:comment
    pragma:keyword
    /*\u00a0two:comment
    \u00a0\u00a0\u00a0lines\u00a0*/:comment
    include:keyword "shared.y":string
    token:keyword NUM:enumMember!
    prechigh:keyword
    left:keyword '*':string UMINUS:enumMember
    preclow:keyword
    lexer:keyword
    state:keyword do:keyword
    ID:enumMember! /a/:regexp
    end:keyword
    end:keyword
    options:keyword
    start:keyword expr:function
    recover:keyword sync:keyword ';':string NUM:enumMember
    expect:keyword 0:number
    rule:keyword
  TOKENS
  EXPECTED_RULES = <<~TOKENS
    /*\u00a0é😀\u00a0*/:comment expr:function! x:parameter! expr:function left:variable! NUM:enumMember \
    x:parameter right:variable! @node:keyword
    shared:function UMINUS:enumMember
    separated_list:keyword NUM:enumMember ',':string
    %inline:keyword other:function! %empty:keyword
    end:keyword
    ----\u00a0inner:keyword
  TOKENS

  def test_tokens_of_each_kind
    assert_equal EXPECTED_HEADER + EXPECTED_RULES, highlighted(HEADER + RULES)
    assert_equal EXPECTED_HEADER + EXPECTED_RULES, highlighted((HEADER + RULES).gsub("\n", "\r\n"))
  end

  def test_a_syntax_error_keeps_the_other_tokens
    # The server follows no include in a grammar with a syntax error.
    expected = EXPECTED_HEADER + EXPECTED_RULES.sub("shared:function", "shared:enumMember")

    assert_equal expected, highlighted(HEADER + RULES.sub("= UMINUS", "= ) UMINUS"))
    assert_equal expected, highlighted(HEADER.sub("token NUM", "token NUM = $") + RULES)
    unfinished = highlighted(HEADER.sub("state S do", "state S") + RULES)

    assert_equal EXPECTED_HEADER.lines.first(10), unfinished.lines.first(10)
  end

  def test_an_empty_or_unknown_document_has_no_tokens
    assert_empty highlighted("")
    Dir.mktmpdir do |directory|
      assert_empty Ibex::LSP::SemanticTokens.new(store(directory), File.join(directory, "none.y")).data
    end
  end

  private

  # One line for each source line with tokens. An exclamation mark follows the type of a declared name.
  def highlighted(source)
    Dir.mktmpdir do |directory|
      directory = File.realpath(directory)
      File.write(File.join(directory, "shared.y"), "fragment\nrule\nshared: NUM\nend\n")
      path = File.join(directory, "main.y")
      documents = store(directory)
      documents.open("file://#{path}", 1, source)
      decode(Ibex::LSP::SemanticTokens.new(documents, path).data, source)
    end
  end

  def store(directory)
    loader = Ibex::Frontend::SourceLoader.new
    Ibex::LSP::DocumentStore.new(Ibex::LSP::Workspace.new(["file://#{File.realpath(directory)}"], loader), loader)
  end

  def decode(data, source)
    lines = source.lines.map { |line| line.encode(Encoding::UTF_16LE) }
    line = start = 0
    entries = data.each_slice(5).map do |line_delta, start_delta, length, type, modifiers|
      start = line_delta.zero? ? start + start_delta : start_delta
      line += line_delta
      text = lines.fetch(line).byteslice(start * 2, length * 2).encode(Encoding::UTF_8).tr(" ", "\u00a0")
      [line, "#{text}:#{Ibex::LSP::SemanticTokens::TYPES.fetch(type)}#{'!' if modifiers == 1}"]
    end
    entries.chunk_while { |left, right| left.first == right.first }
           .map { |group| "#{group.map(&:last).join(' ')}\n" }.join
  end
end
