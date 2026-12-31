# frozen_string_literal: true

require_relative "../test_helper"

# Each action has a brace or a quote that does not count, because Ruby reads it as part of a literal.
class ActionScannerTest < Minitest::Test
  LITERALS = <<~'RUBY'.lines(chomp: true).freeze
    result = 'it\'s }'
    result = "\"}" + '}'
    result = %q(a \) } (b }) })
    result = %q|a } b|
    result = %-a \- }-
    result = /[[}]/ =~ '}'
    result = /#}/
    result = /[#{'}/'}]}/
    result = '\\' + '}'
    result = /\/}/
    result = /[/}]/
    result = $'
    result = $`
    result = $"
    x = $/; y = '}'
    result = ?}
    result = ?\}
    result = ?\C-}
    raise if /}/ =~ val[0]
    return /}/
    puts /}/
    result = /[}\/]/i
    result = /#{x["}"]}}/
    result = %q(})
    result = %Q{a #{b("}")} c}
    result = %w[a } b]
    result = "#{x("}")}}"
    result = "#{?}}"
    result = "#{{ a: %(}) }}"
    x = val.reduce(:/); y = '}/'
    x = val.reduce(:%); y = ')}'
    x = [:/, :*]; y = '/}'
    x = { op: :/ }; y = '/}'
    val.inject :/; y = '/}'
    result = val[0] / ?}
    result = val[0] ? ?} : ?{
    result = "a" ..?}
    result = 1 / /}/.match(val[0]).size
    def quote(x) ?} end
  RUBY
  OPERATORS = <<~RUBY.lines(chomp: true).freeze
    result = val[0]<<val[1]
    result <<val[1]
    result = val[0]%-val[1]
    result = val[0]%(a)
    result = (a)/2 + '/}'.size
    result = val[0]/val[1]; x = '/}'
    result = x.nil?? '}' : 1
    result = val[0]?'}':1
    result = val[0] ?'}':1
    result = a ? b :/}/
    a = 2; result = a /b + '}/'.size
    result = x.if / 2 + '/}'.size
    result = foo? / 2 + '/}'.size
    result = val[0]<<A
    result = x ? val[0]:/}/
    result = x ? y :%w[}].size
    result = %w[}]<<val
    result = ?{ / x + '}/'.size
    result = %Q<}>%?}
    result = [:%, :/ / 2, '/}']
  RUBY
  UNTERMINATED = {
    "'a" => "2:12: unterminated ' string in action", "\"\#{{" => "2:13: unterminated string interpolation",
    "%w[a" => "2:12: unterminated percent literal", "x = /a" => "2:16: unterminated regular expression",
    "<<E\n" => "2:12: unterminated heredoc E", "{" => "2:10: unterminated action"
  }.freeze

  def test_a_brace_inside_a_literal_does_not_close_the_action
    multiline = ["x = 1\n/}/ =~ y", "a # }\nb", "a <<'b\nc'\n'}'", "result = <<A + <<~'B C'\n}\nA\n  {\n  B C\n",
                 "a\n=begin }\n }\n=end }\nb", "a =begin\n1\nend"]
    [*LITERALS, *multiline].each do |code|
      assert_equal " #{code} ", scan(code), code
    end
  end

  def test_an_operator_does_not_start_a_literal
    OPERATORS.each { |code| assert_equal " #{code} ", scan(code), code }
  end

  def test_an_unterminated_literal_is_reported_where_it_starts
    UNTERMINATED.each do |code, message|
      error = assert_raises(Ibex::Error, code) { scan(code) }
      assert_equal "scan.y:#{message}", error.message, code
    end
  end

  def test_the_action_is_located_at_its_opening_brace
    ast = Ibex::Frontend::Parser.new("class P rule\nstart: A\n  { 1 }\nend", file: "scan.y").parse
    assert_equal [3, 3], ast.rules.first.alternatives.first.action.loc.to_h.values_at(:line, :column)
  end

  private

  def scan(code)
    ast = Ibex::Frontend::Parser.new("class P rule\nstart: A { #{code} }\n | B\nend", file: "scan.y").parse
    ast.rules.first.alternatives.first.action.code
  end
end
