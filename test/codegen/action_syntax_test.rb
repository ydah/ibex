# frozen_string_literal: true

require_relative "../test_helper"

class ActionSyntaxTest < Minitest::Test
  def test_reports_the_location_of_each_action_that_ruby_cannot_parse
    assert_equal [[3, 10], [4, 27]], invalid_actions(<<~GRAMMAR)
      class P
      rule
      start: A { result = val[0 }
           | B { result = 1 } C {
               if val[0]
                 result = 2
             }
      end
    GRAMMAR
  end

  def test_reports_an_inline_rule_once_at_its_own_action
    assert_equal [[6, 17]], invalid_actions(<<~GRAMMAR)
      class P
      pragma extended
      rule
      start: item X { result = val[0] }
           | item Y { result = val[0] }
      %inline item: A { result = val[ } | B { result = 1 }
      end
    GRAMMAR
  end

  def test_accepts_locations_named_references_heredocs_and_early_returns
    assert_empty invalid_actions(<<~'GRAMMAR')
      class P
      pragma extended
      rule
      start: A:left B { result = left /2 }
           | A { result = @1; @$ }
           | B { return 3 }
           | C { result = <<~TEXT
                   #{val[0]} }
                 TEXT
               }
      end
    GRAMMAR
  end

  private

  def invalid_actions(source)
    grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "p.y").parse).normalize
    warnings = Ibex::Codegen::ActionSyntax.warnings(grammar)
    assert(warnings.all? { |warning| warning[:type] == :invalid_action })
    warnings.map { |warning| warning[:loc].values_at(:line, :column) }.sort
  end
end
