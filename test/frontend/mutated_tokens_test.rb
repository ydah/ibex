# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/frontend/regenerator"

# The generated parser and the handwritten one that generates it accept the same changed grammars.
class MutatedTokensTest < Minitest::Test
  Frontend = Ibex::Frontend
  PATHS = %w[comprehensive.y extended.y edge.y parameterized.y lexer.y].map do |name|
    File.expand_path("../fixtures/grammar/#{name}", __dir__)
  end.freeze

  def test_both_parsers_accept_the_same_token_sequences
    random = Random.new(1)
    counts = Hash.new(0)
    400.times do
      tokens = changed_tokens(random)
      mode = %i[default extended].sample(random: random)
      expected = parse(Frontend::BootstrapParser, tokens, mode)

      assert expected == parse(Frontend::GeneratedParser, tokens, mode), tokens.map(&:value).inspect
      counts[expected.class] += 1
    end
    assert_operator counts[Hash], :>, 100
    assert_operator counts[NilClass], :>, 100
  end

  private

  def changed_tokens(random)
    tokens = sources.sample(random: random)
    # The generated parser also checks the class name, which comes first.
    index = random.rand((tokens.index { |token| token.value == "token" })..(tokens.length - 3))
    before, (token, following), after = tokens.take(index), tokens[index, 2], tokens.drop(index + 2)
    other = sources.flatten.reject { |candidate| candidate.type == :eof }.sample(random: random)
    replacement = Frontend::Token.new(type: other.type, value: other.value, location: token.location, span: token.span)
    changed = [[following], [following, token], [token, token, following], [replacement, following]]
    [*before, *changed.sample(random: random), *after]
  end

  def sources
    @sources ||= PATHS.map { |path| Frontend::Lexer.new(File.read(path), file: "mutated.y").tokenize }
  end

  def parse(parser, tokens, mode)
    without_alternative_places(parser.new(tokens, mode: mode).parse.to_h)
  rescue Ibex::Error
    nil
  end

  # An alternative with only `= NAME` starts at the sign for one parser and at the name for the other.
  def without_alternative_places(value)
    case value
    when Array then value.map { |child| without_alternative_places(child) }
    when Hash
      kept = value[:node] == "Alternative" ? value.except(:loc) : value
      kept.transform_values { |child| without_alternative_places(child) }
    else value
    end
  end
end
