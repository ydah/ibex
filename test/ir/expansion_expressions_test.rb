# frozen_string_literal: true

require_relative "../test_helper"

# The origin of a generated rule shows the item that the author wrote.
class ExpansionExpressionsTest < Minitest::Test
  EXPRESSIONS = [
    "separated_list(A, ','):l", "separated_nonempty_list(B, ';')", "pair(A, B)*", "pair(A, B):p?", "(A | B):g+",
    "(A pair(A, B) | separated_nonempty_list(B, ';'))?"
  ].freeze

  def test_the_expression_of_an_expansion_is_the_source_text
    EXPRESSIONS.each do |expression|
      source = "class P\npragma extended\ntoken A B\nrule\ns: #{expression}\npair(X, Y): X Y\nend\n"
      grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "g.y").parse).normalize
      rendered = grammar.productions.filter_map { |production| production.origin[:expression] }

      assert_includes rendered, expression
    end
  end
end
