# frozen_string_literal: true

require_relative "../test_helper"

# Every way to call the grammar parser gives the same answer, whatever was called before.
class FrontendParserEntryPointsTest < Minitest::Test
  SOURCES = {
    root: "class P\nrule\n## About s.\ns: 'x'\nend\n",
    fragment: "fragment\nrule\ns: 'x'\nend\n",
    syntax: "class P\nrule\ns: (\nt: )\nend\n",
    lexical: "class P\nrule\ns: `\nt: `\nend\n",
    encoding: "class P\nrule\ns: 'x' # \xFF\nend\n"
  }.freeze
  CALLS = %i[parse parse_fragment parse_document parse_source_document parse_with_diagnostics].freeze
  # The entry points that accept each source.
  ACCEPTED = { root: CALLS - [:parse_fragment], fragment: %i[parse_fragment parse_source_document] }.freeze

  def test_the_answers_do_not_depend_on_the_calls_before
    SOURCES.each do |name, source|
      answers = CALLS.to_h { |call| [call, answer(parser(source), call)] }
      CALLS.repeated_permutation(3) do |calls|
        parser = parser(source)
        assert_equal answers.values_at(*calls), calls.map { |call| answer(parser, call) }, [name, calls].inspect
      end
      accepted = CALLS.select { |call| answers.fetch(call).first == :accepted }
      assert_equal ACCEPTED.fetch(name, []), accepted, name
      assert_operator accepted.map { |call| answers.fetch(call).last(2) }.uniq.length, :<=, 1, name
    end
  end

  def test_the_first_diagnostic_is_the_error_of_the_other_entry_points
    SOURCES.slice(:syntax, :lexical, :encoding).each do |name, source|
      errors = (CALLS - [:parse_with_diagnostics]).map { |call| answer(parser(source), call) }
      result = parser(source).parse_with_diagnostics

      assert_equal [[:rejected, result.diagnostics.first.to_s]], errors.uniq, name
      (1..3).each do |limit|
        assert_equal result.diagnostics.first(limit).map(&:to_h),
                     parser(source).parse_with_diagnostics(max_diagnostics: limit).diagnostics.map(&:to_h), name
      end
    end
  end

  def test_a_fragment_is_not_a_root
    message = "g.y:1:1: a fragment is not a complete grammar; use a grammar that includes it"

    assert_equal [:rejected, message], answer(parser(SOURCES.fetch(:fragment)), :parse)
    assert_equal [message], parser(SOURCES.fetch(:fragment)).parse_with_diagnostics.diagnostics.map(&:to_s)
    { "token ;\nrule\ns: A\nt: )" => [2, 5], "rule\ns: A\n@" => [4] }.each do |body, lines|
      found = parser("fragment\n#{body}\nend\n").parse_with_diagnostics.diagnostics
      assert_equal(lines, found.map { |diagnostic| diagnostic.location.line })
    end
  end

  def test_tokens_give_the_tree_of_their_source_without_a_document
    tokens = Ibex::Frontend::Lexer.new(SOURCES.fetch(:root), file: "g.y").tokenize
    parser = Ibex::Frontend::Parser.new(tokens, file: "g.y", mode: :extended)

    assert_equal parser(SOURCES.fetch(:root)).parse.rules.map(&:lhs), parser.parse.rules.map(&:lhs)
    result = parser.parse_with_diagnostics
    assert_equal [[], nil], [result.diagnostics, result.document]
    %i[parse_document parse_source_document].each do |call|
      error = assert_raises(ArgumentError) { parser.public_send(call) }
      assert_equal "source document parsing requires String source", error.message
    end
  end

  def test_arguments
    assert_raises(ArgumentError) { Ibex::Frontend::Parser.new("", mode: :other) }
    [0, -1, 1.5, nil, "2"].each do |limit|
      assert_raises(ArgumentError) { parser("").parse_with_diagnostics(max_diagnostics: limit) }
    end
  end

  private

  def parser(source) = Ibex::Frontend::Parser.new(source, file: "g.y", mode: :extended)

  def answer(parser, call)
    value = parser.public_send(call)
    return [value.success? ? :accepted : :rejected, *summary(value)] if call == :parse_with_diagnostics

    document = value if value.is_a?(Ibex::Frontend::SourceDocument)
    [:accepted, document&.source, *tree(document ? document.ast : value)]
  rescue Ibex::Error => e
    [:rejected, e.message]
  end

  def summary(result)
    [result.diagnostics.map(&:to_h), result.document&.source, *tree(result.ast)]
  end

  def tree(ast) = [ast.class, ast&.rules&.map { |rule| [rule.lhs, rule.loc.to_s, rule.documentation] }]
end
