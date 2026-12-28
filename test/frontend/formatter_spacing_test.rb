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
