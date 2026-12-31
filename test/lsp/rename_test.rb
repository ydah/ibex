# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/lsp"
require "tmpdir"

# Renames each symbol of a grammar with every declaration that names symbols. Only the name may change in the grammar.
class LSPRenameTest < Minitest::Test
  SOURCE = <<~'GRAMMAR'
    class P # é
    pragma extended
    %recover sync: SEMI
    %on_error_reduce stmt
    %printer NUM { value.to_s }
    %test accept "1 ;"
    token NUM SEMI ID UMINUS
    type NUM "Integer"
    display NUM "number"
    prechigh
      left '*'
      nonassoc UMINUS
    preclow
    convert
      ID "Token::ID"
    end
    lexer
      skip /[ \n]+/
      NUM /\d+/
      ID /[a-z]+/ { emit :SEMI if false; lexeme }
      SEMI ";"
      on '*' { emit '*' }
      on '-' { "é"; emit(:UMINUS) }
      on '(' { emit '(' }
      on ')' { emit ')' }
      state STR do
        SEMI "!"
      end
    end
    start start program list
    rule
    start: left:right NUM | left
    left: ID
    program: stmts
    stmts: stmt SEMI | stmts stmt SEMI | =UMINUS
    stmt: expr:e { result = e } | ID { val[0] } ID?:opt | "é" pair(NUM, expr)
    expr: expr '*' expr | UMINUS expr =UMINUS | NUM | wrapped
    %inline wrapped: '(' ID:inner ')' { inner }
    list: separated_list(NUM, SEMI) ID* ID+ (ID NUM)? | pair(ID, list)
    pair(X, Y): X Y X =NUM
    end
  GRAMMAR
  NAMES = { "NUM" => 11, "SEMI" => 8, "ID" => 11, "UMINUS" => 6, "program" => 2, "stmts" => 3, "stmt" => 4, "expr" => 6,
            "list" => 3, "wrapped" => 2, "pair" => 3, "X" => 3, "Y" => 2, "STR" => 1,
            "start" => 2, "left" => 3, "right" => 1, "inner" => 2, "e" => 2, "opt" => 1 }.freeze

  def test_a_new_name_leaves_the_rest_of_the_grammar_unchanged
    names = identifiers.map do |name, position|
      edits = index.rename(@path, position, "zz_#{name}").fetch("documentChanges").fetch(0).fetch("edits")
      renamed = apply(edits)

      assert_equal without_places(normalize(SOURCE)), without_places(normalize(renamed), "zz_#{name}" => name), name
      assert_equal edits.length, index.references(@path, position, include_declaration: true).length
      assert_equal [name], edits.map { |edit| text(edit.fetch("range")) }.uniq
      [name, edits.length]
    end
    assert_equal NAMES.sort, names.uniq.sort
  end

  def test_rejected_names
    { "NUM" => ["SEMI", "expr", "token", "a-b", "", nil], "X" => ["Y"], "stmt" => ["pair"] }.each do |name, taken|
      position = identifiers.find { |other, _| other == name }.last
      taken.each { |value| assert_raises(Ibex::LSP::ProtocolError) { index.rename(@path, position, value) } }
    end
    refute_nil index.rename(@path, identifiers.find { |name, _| name == "stmt" }.last, "X")
  end

  private

  # The positions of the names that can be renamed.
  def identifiers
    @identifiers ||= SOURCE.lines.each_with_index.flat_map do |line, number|
      starts = line.length.times.select { |column| line[0, column + 1].match?(/(?<![A-Za-z])[A-Za-z]\z/) }
      starts.map { |column| [line[column..][/\A[A-Za-z]+/], { "line" => number, "character" => column }] }
            .select { |_name, position| prepared?(position) }
    end
  end

  def prepared?(position)
    index.prepare_rename(@path, position)
  rescue Ibex::LSP::ProtocolError
    false
  end

  def index
    @index ||= Dir.mktmpdir("ibex-lsp-rename") do |directory|
      loader = Ibex::Frontend::SourceLoader.new
      root = "file://#{File.realpath(directory)}"
      store = Ibex::LSP::DocumentStore.new(Ibex::LSP::Workspace.new([root], loader), loader)
      store.open("#{root}/grammar.y", 1, SOURCE)
      @path = File.join(File.realpath(directory), "grammar.y")
      Ibex::LSP::SymbolIndex.new(store, @path)
    end
  end

  # All characters of the source take one UTF-16 unit.
  def apply(edits)
    lines = SOURCE.lines
    edits.sort_by { |edit| edit.fetch("range").fetch("start").values }.reverse_each do |edit|
      range = edit.fetch("range")
      line = lines.fetch(range.dig("start", "line"))
      line[range.dig("start", "character")...range.dig("end", "character")] = edit.fetch("newText")
    end
    lines.join
  end

  def text(range)
    SOURCE.lines.fetch(range.dig("start", "line"))[range.dig("start", "character")...range.dig("end", "character")]
  end

  def normalize(source)
    ast = Ibex::Frontend::Parser.new(source, file: "grammar.y", mode: :extended).parse
    JSON.parse(Ibex::IR::Serialize.dump(Ibex::Normalizer.new(ast, mode: :extended).normalize))
  end

  def without_places(value, names = {})
    case value
    when Hash
      value.except("column", "loc", "location")
           .to_h { |key, child| [key, child].map { |part| without_places(part, names) } }
    when Array then value.map { |child| without_places(child, names) }
    when String then names.reduce(value) { |text, (from, to)| text.gsub(/\b#{from}\b/, to) }
    else value
    end
  end
end
