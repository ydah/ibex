# frozen_string_literal: true

require_relative "../test_helper"

class StringLiteralTest < Minitest::Test
  # Ruby evaluates the same line, so each literal states its own expected value.
  LITERALS = <<~'RUBY'.lines(chomp: true).freeze
    'a\'b\\c\n\d'
    '\\\''
    "plain あé"
    "\"\\\/\'\q\d\#\あ"
    "\a\b\e\f\n\r\s\t\v"
    "\0\7\12\101\1011"
    "\x41\x9\xE3\x81\x82"
    "\u3042\u{41}\u{ 41  1F600 }"
  RUBY

  def test_a_literal_has_the_value_that_ruby_reads
    [*LITERALS, "\"a\\\nb\"", "\"a\nb\""].each do |literal|
      expected = eval(literal) # rubocop:disable Security/Eval
      actual = Ibex::Frontend::StringLiteral.decode(literal)
      assert_equal expected, actual, literal
      assert_equal Encoding::UTF_8, actual.encoding, literal
    end
    assert_equal "\#{a}", Ibex::Frontend::StringLiteral.decode("\"\#{a}\"")
  end

  def test_an_escape_without_a_text_value_is_rejected
    ['"\C-a"', '"\M-a"', '"\ca"', '"\xZ"', '"\u12"', '"\u{}"'].each do |literal|
      error = assert_raises(RuntimeError, literal) { Ibex::Frontend::StringLiteral.decode(literal) }
      assert_match(/\Aunsupported escape \\/, error.message)
    end
    ['"\xFF"', '"\uD800"', '"\u{110000}"'].each do |literal|
      error = assert_raises(RuntimeError, literal) { Ibex::Frontend::StringLiteral.decode(literal) }
      assert_equal "escapes do not form valid UTF-8 text", error.message
    end
  end
end
