# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/frontend/regenerator"

# The generated parser and the handwritten one that generates it accept the same changed grammars.
class MutatedTokensTest < Minitest::Test
  Frontend = Ibex::Frontend
  PATHS = %w[comprehensive.y extended.y edge.y parameterized.y lexer.y].map do |name|
    File.expand_path("../fixtures/grammar/#{name}", __dir__)
  end.freeze
  # The declarations that the files above do not use.
  DECLARATIONS = <<~GRAMMAR
    class Declared < Base
    pragma extended
    pragma cst
    token A B "b" C
    include "part.y"
    options no_result_var
    expect 1
    %expect-rr 2
    %param context "Context"
    %param plain
    %printer A { value.inspect }
    %recover sync: A B
    %on_error_reduce list item
    %test accept "a b"
    %test reject "b"
    prechigh
      left A
      %precedence B
    preclow
    display A "first"
    type item "Integer"
    parser
      algorithm lalr
      entries isolated
    end
    lexer
      skip /\\s+/
      A /a/
      B "b"
      on /c/ { emit :C }
      state QUOTED do
        C "c"
      end
    end
    start list item
    rule
    list: %empty | list item @node List(items, last)
    item: A:first (B | C)? @node Item(name) | separated_list(A, B) =A | "b"+ =B
    end
  GRAMMAR

  def test_both_parsers_accept_the_same_token_sequences
    random = Random.new(1)
    counts = Hash.new(0)
    1200.times do
      tokens = changed_tokens(random)
      mode = %i[default extended].sample(random: random)
      expected = parse(Frontend::BootstrapParser, tokens, mode)

      assert expected == parse(Frontend::GeneratedParser, tokens, mode), tokens.map(&:value).inspect
      counts[expected.class] += 1
    end
    assert_operator counts[Hash], :>, 100
    assert_operator counts[NilClass], :>, 100
  end

  def test_both_parsers_give_the_same_tree_for_the_sources
    sources.each do |tokens|
      expected = parse(Frontend::BootstrapParser, tokens, :extended)

      refute_nil expected
      assert_equal expected, parse(Frontend::GeneratedParser, tokens, :extended)
    end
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
    @sources ||= [*PATHS.map { |path| File.read(path) }, DECLARATIONS].map do |source|
      Frontend::Lexer.new(source, file: "mutated.y").tokenize
    end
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
