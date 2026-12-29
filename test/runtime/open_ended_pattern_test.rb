# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/runtime/open_ended_pattern"

class OpenEndedPatternTest < Minitest::Test
  PATTERNS = [
    /a/, /ab/, /a+b/, /a(b\*)?/, /a|ab*/, %r{/\*.*?\*/}m, %r{/\*(?~\*/)\*/}, /a(?!b)/, /a(?=b*a)/, /ab\b/, /a$/,
    /(?<=a)b|a/, /a(?<!b)b/, /(?>a*)b/, /a++b/, /a{2}/, /a{1,2}?b/, /[ab]+\*/, /[^a]+a/, /[[:alpha:]&&[^b]]b/,
    /(?<name>a)b/, /(?-m:a.)b/, /(?m:a.)b/, /a (?# b ) b # c
     */x, /a(?#x){2}/, %r{\p{L}/}, /\u{61}\x62/, /a\Z/, /a\z/, /AB/i, /a\R/, /a\Xb/, %r{a/?}, /{?a/, /\Aa*?b/,
    /(?#x)a(?#y)b/, /(?x: a b )\*/, /(?mx: a . # c
 )b/, /a (?-x:b ?)\*/x, /a (?-ix:b ?) a/x, /a (?m: b ) \*/x,
    /(?x: a + # (
 )b/, /a (?-x:b ?#?)\*/x, /a (?m:b # (
 )\*/x
  ].freeze
  UNSUPPORTED = [/(a)\1/, /(?<x>a)\k<x>/, /(?<x>a\g<x>?b)/, /a\Kb/, /(a)?(?(1)b|a)/, /\Ga/, /(?~a|b)/, /é/i].freeze
  TEXTS = (0..5).flat_map { |length| ["a", "b", "*", "/", "\n"].repeated_permutation(length).map(&:join) }.freeze

  def test_a_match_that_is_not_open_ended_does_not_change
    PATTERNS.each do |pattern|
      anchored = Regexp.new("\\A(?:#{pattern.source})", pattern.options)
      open_ended = Ibex::Runtime::OpenEndedPattern.compile([anchored])
      matches = TEXTS.to_h { |text| [text, anchored.match(text)&.end(0)] }
      closed = matches.reject { |text, _| match?(open_ended, text) }
      changed = matches.select do |text, match|
        (0...text.length).any? { |length| closed.fetch(text[0, length], match) != match }
      end
      assert_empty changed, pattern.inspect
      refute_empty closed.compact, pattern.inspect unless pattern.source.match?(/\\[zZ]|\$/)
    end
  end

  def test_one_pattern_covers_all_rules
    pattern = Ibex::Runtime::OpenEndedPattern.compile([/\Aa(?:bc)?/, /\A\*b/])

    assert_equal([true, true, false, true, false], ["a", "ab", "aa", "*", "**"].map { |text| match?(pattern, text) })
  end

  def test_other_letters_are_rewritten_when_the_case_matters
    pattern = Ibex::Runtime::OpenEndedPattern.compile([/éa/, /b/])

    assert_equal([true, true, false], %w[é éa éab].map { |text| match?(pattern, text) })
  end

  def test_does_not_rewrite_patterns_that_repeat_or_skip_matched_text
    UNSUPPORTED.each { |pattern| assert_nil Ibex::Runtime::OpenEndedPattern.compile([/a/, pattern]), pattern.inspect }
  end

  private

  def match?(pattern, text) = !StringScanner.new(text).match?(pattern).nil?
end
