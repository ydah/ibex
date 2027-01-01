# frozen_string_literal: true

require_relative "../test_helper"
require "stringio"
require "tmpdir"

# A document must give back the values that it was written from, so that a command does the same with both.
class SerializeRoundTripTest < Minitest::Test
  FIXTURES = File.expand_path("../fixtures/document_corruptions", __dir__)
  GALLERY = File.expand_path("../../gallery", __dir__)
  CONFLICTS = <<~GRAMMAR
    class Conflicts
    prechigh
      nonassoc '='
      left '+'
    preclow
    rule
    s: IF s | IF s ELSE s | e | a X | b X
    e: e '+' e | e '=' e | N
    a: A B
    b: A B
    unused: UNUSED
    end
  GRAMMAR

  def test_values_keep_their_types
    sources = Dir[File.join(FIXTURES, "*.y"), File.join(GALLERY, "*/grammar.y")].map { |path| File.read(path) }
    [CONFLICTS, *sources].each do |source|
      grammar = normalize(source)
      algorithm = grammar.parser_contract.algorithm.value || :lalr
      isolated = grammar.parser_contract.entries.value == :isolated
      automaton = Ibex::LALR::Builder.new(grammar, algorithm: algorithm, entry_isolation: isolated).build

      [grammar, automaton].each do |value|
        assert_equal value.to_h, Ibex::IR::Serialize.load(Ibex::IR::Serialize.dump(value)).to_h
      end
    end
  end

  def test_commands_do_the_same_with_a_grammar_and_its_documents
    Dir.mktmpdir("ibex-round-trip") do |directory|
      grammar, document, automaton = %w[g.y g.json a.json].map { |name| File.join(directory, name) }
      File.write(grammar, CONFLICTS)
      invoke("--emit=grammar-ir", "-o", document, grammar)
      invoke("--emit=automaton-ir", "-o", automaton, grammar)
      expected = generated(directory, grammar)

      assert_includes expected.first, "unreachable nonterminal unused"
      assert_equal expected, generated(directory, document, "--from=grammar-ir")
      assert_equal expected, generated(directory, automaton, "--from=automaton-ir")
      [document, automaton].each do |path|
        assert_equal invoke("diff", "--format=text", grammar, grammar), invoke("diff", "--format=text", grammar, path)
      end
    end
  end

  def test_a_document_that_ibex_writes_is_valid
    { "a precedence from a nonterminal" => "s: A A = t | t\nt: B\n",
      "a warning about a missing value" => "s: { result = val[0] } A\n" }.each do |name, rules|
      grammar = normalize("class P\nrule\n#{rules}end\n")

      [grammar, Ibex::LALR::Builder.new(grammar).build].each do |value|
        document = Ibex::IR::Serialize.dump(value)
        assert_equal value.to_h, Ibex::IR::Validator.validate(document).to_h, name
      end
    end
  end

  def test_a_warning_of_an_unknown_type_is_shown_by_its_name
    Dir.mktmpdir("ibex-round-trip") do |directory|
      path = File.join(directory, "g.json")
      document = JSON.parse(Ibex::IR::Serialize.dump(normalize(CONFLICTS)))
      document["warnings"].first["type"] = "later_version"
      File.write(path, JSON.generate(document))

      assert_match(/:\d+:\d+: warning: later_version$/, generated(directory, path, "--from=grammar-ir").first)
    end
  end

  private

  def normalize(source)
    ast = Ibex::Frontend::Parser.new(source, file: "g.y", mode: :extended).parse
    Ibex::Normalizer.new(ast, mode: :extended).normalize
  end

  def generated(directory, input, *options)
    parser, report = %w[p.rb p.output].map { |name| File.join(directory, name) }
    messages = invoke(*options, "--warnings=all", "-v", "-O", report, "-o", parser, input).last
    messages = messages.lines.grep_v(/: note: `ibex explain /).join # Only a grammar file has this note.
    [messages.gsub(/^\S+?(?=:\d+:\d+: )/, "INPUT"), File.read(report), File.read(parser)]
  end

  def invoke(*arguments)
    output = StringIO.new
    errors = StringIO.new
    status = Ibex::CLI.start(arguments, stdout: output, stderr: errors)
    assert_equal 0, status, errors.string
    [output.string, errors.string]
  end
end
