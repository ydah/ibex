# frozen_string_literal: true

require_relative "../test_helper"

# The formatter keeps the meaning and the comments of a grammar, however the grammar is laid out.
class FormatterSpacingTest < Minitest::Test
  SOURCE = File.read(File.expand_path("../fixtures/document_corruptions/grammar.y", __dir__))
  GAPS = [" ", "   ", "\t", "\n", "\n\n\n", " # c\n", " /* c */ ", " /* c\n */"].freeze

  def test_keeps_the_rule_boundaries_after_comments
    source = <<~GRAMMAR
      class P
      rule
          first: # one
              A:a # two
          B
        | C
      /* three
      */ second:A:end
      end
    GRAMMAR
    expected = <<~GRAMMAR
      class P
      rule
        first : # one
          A:a # two
          B
          | C
        /* three
      */
        second : A:end
      end
    GRAMMAR

    assert_equal expected, format(source)
    assert_equal expected, format(expected)
  end

  def test_the_layout_of_every_declaration
    source, expected = %w[source formatted].map do |name|
      File.read(File.expand_path("../fixtures/formatter/#{name}.y", __dir__))
    end
    spread = document(source).cst.each_cons(2).map do |before, segment|
      segment.kind == :whitespace && !before.text.end_with?("\n") ? "\t  " : segment.text
    end
    spread = document(source).cst.first.text + spread.join
    refute_equal source, spread

    [source, spread, expected].each { |text| assert_equal expected, format(text) }
    windows = source.gsub("\n", "\r\n")
    assert_equal expected.gsub("\n", "\r\n"), format(windows)
  end

  def test_text_around_a_grammar
    { "\n\nclass P\nrule\ns: A\nend" => "\n\nclass P\nrule\n  s : A\nend\n",
      "  class P\nrule s: A end\n\n\n" => "class P\nrule\n  s : A\nend\n\n\n",
      " # c\nclass P rule s: A end # d" => "# c\nclass P\nrule\n  s : A\nend # d",
      "class P rule s: A end # d\n" => "class P\nrule\n  s : A\nend # d\n",
      "class P rule s: A end\n---- inner" => "class P\nrule\n  s : A\nend\n---- inner" }.each do |source, expected|
      assert_equal expected, format(source)
    end
  end

  def test_formats_any_spacing_and_comments
    random = Random.new(1)
    segments = document(SOURCE).cst
    checked = 300.times.count do
      source = with_random_gaps(segments, random)
      next unless parses?(source)

      formatted = format(source)
      assert_equal formatted, format(formatted), source
      assert_equal fixed_segments(source), fixed_segments(formatted), source
      true
    end
    assert_operator checked, :>, 100
  end

  private

  # The change can end a rule or a name early, so the result is not always a grammar.
  def with_random_gaps(segments, random)
    rate = [0.02, 0.1, 0.4].sample(random: random)
    segments.map do |segment|
      gap?(segment) && random.rand < rate ? GAPS.sample(random: random) : segment.text
    end.join
  end

  def parses?(source)
    Ibex::Frontend::Parser.new(source, file: "format.y", mode: :extended).parse
  rescue Ibex::Error
    false
  end

  def fixed_segments(source) = document(source).cst.reject { |segment| gap?(segment) }.map(&:text)
  def gap?(segment) = %i[whitespace newline].include?(segment.kind)
  def document(source) = Ibex::Frontend::Lexer.new(source, file: "format.y").tokenize_document
  def format(source) = Ibex::Frontend::Formatter.format(source, file: "format.y", mode: :extended)
end
