# frozen_string_literal: true

require_relative "test_helper"
require "ibex/analysis/recognizer"

class RecognizerTest < Minitest::Test
  TERMINALS = %w[A B].freeze
  LENGTH = 4

  def test_accepts_exactly_the_sentences_that_random_grammars_derive
    random = Random.new(11)
    checked = 0
    200.times do
      grammar = random_grammar(random)
      language = derived_sentences(grammar)
      recognizer = Ibex::Analysis::Recognizer.new(grammar)
      (0..LENGTH).flat_map { |length| TERMINALS.repeated_permutation(length).to_a }.each do |tokens|
        assert_equal language.include?(tokens), recognizer.accept?(tokens),
                     "#{tokens.inspect} in #{grammar.productions.map { |rule| [rule.lhs, rule.rhs] }.inspect}"
      end
      checked += 1 unless language.empty?
    end
    assert_operator checked, :>, 100
  end

  def test_rejects_unknown_tokens
    recognizer = Ibex::Analysis::Recognizer.new(normalize("class P\nrule\ns: A\nend\n"))

    refute recognizer.accept?(%w[Z])
    refute recognizer.accept?(%w[s])
  end

  private

  def normalize(source)
    Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "recognizer.y").parse).normalize
  end

  def random_grammar(random)
    symbols = TERMINALS + %w[s x y]
    rules = %w[s x y].map do |name|
      alternatives = Array.new(random.rand(1..3)) do
        Array.new(random.rand(0..3)) { symbols.sample(random: random) }.join(" ")
      end
      "#{name}: #{alternatives.join(' | ')}\n"
    end
    normalize("class P\ntoken A B\nrule\n#{rules.join}end\n")
  end

  def derived_sentences(grammar)
    language = grammar.symbols.to_h { |symbol| [symbol.id, Set.new(symbol.terminal? ? [[symbol.name]] : [])] }
    loop do
      before = language.values.sum(&:size)
      grammar.productions.each { |rule| language[rule.lhs].merge(expand(rule.rhs, language)) }
      break if language.values.sum(&:size) == before
    end
    language[grammar.symbol(grammar.start).id]
  end

  def expand(rhs, language)
    rhs.reduce([[]]) do |prefixes, id|
      prefixes.product(language[id].to_a).map(&:flatten).uniq.reject { |tokens| tokens.length > LENGTH }
    end
  end
end
