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

  def test_reports_bison_notation_unless_the_action_can_match_a_pattern
    {
      "$$ = $1 + $12" => ["$$; write result", "$1; write val[0]", "$12; write val[11]"], "$$ ||= $1 + $1" =>
        ["$$; write result", "$1; write val[0]"], "result = $$" => [], "result = '$1' # $$ = $1" => [],
      "val[0] =~ /(a)/; $1" => [], "val[0].match(val[1]); $1" => [], "case val[0] when NAME then $1 end" => [],
      "result = @$; $0; $~" => []
    }.each do |action, expected|
      assert_equal expected, bison_values("class P\nrule\ns: A { #{action}\n }\nend\n"), action
    end
    assert_equal ["$$; return it"], bison_values("class P\noptions no_result_var\nrule\ns: A { $$ = 1 }\nend\n")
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

  def test_reports_the_user_code_block_that_ruby_cannot_parse
    broken = "def x\n  1 +\nend\n"
    grammar = "class P\nrule\nstart: A\nend\n"
    %w[header inner footer].each do |name|
      warnings = user_code_warnings("#{grammar}---- #{name}\n#{broken}")

      assert_equal [{ type: :invalid_user_code, symbol: name, line: 6 }], warnings
    end
    wrapped = "#{grammar}---- header\nmodule M\n---- footer\nend\n---- inner\n"

    assert_empty user_code_warnings("#{wrapped}def x = 1\n")
    assert_equal [{ type: :invalid_user_code, symbol: "inner", line: 10 }], user_code_warnings(wrapped + broken)
  end

  def test_reports_a_lexer_action_that_ruby_cannot_parse
    assert_equal [[5, 2], [8, 4]], invalid_actions(<<~GRAMMAR)
      class P
      pragma extended
      token A B
      lexer
       A /a/ { Integer(lexeme }
       B /b/ { |text| text /2 }
       state S do
         on /c/ { |text| emit(:A, text }
       end
      end
      rule
      start: A B
      end
    GRAMMAR
  end

  def test_reports_a_value_printer_that_ruby_cannot_parse
    assert_equal [[4, 1]], invalid_actions(<<~GRAMMAR)
      class P
      pragma extended
      printer A { value.to_s }
      printer B { value.( }
      rule
      start: A B
      end
    GRAMMAR
  end

  private

  def syntax_warnings(source)
    grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "p.y").parse).normalize
    Ibex::Codegen::ActionSyntax.warnings(grammar)
  end

  def user_code_warnings(source)
    syntax_warnings(source).map do |warning|
      { type: warning[:type], symbol: warning[:symbol], line: warning[:loc][:line] }
    end
  end

  def bison_values(source)
    syntax_warnings(source).filter_map { |warning| warning[:symbol] if warning[:type] == :bison_value }
  end

  def invalid_actions(source)
    warnings = syntax_warnings(source)
    assert(warnings.all? { |warning| warning[:type] == :invalid_action })
    warnings.map { |warning| warning[:loc].values_at(:line, :column) }.sort
  end
end
