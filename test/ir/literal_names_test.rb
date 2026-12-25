# frozen_string_literal: true

require_relative "../test_helper"
require "tmpdir"

class LiteralNamesTest < Minitest::Test
  def test_spellings_with_one_value_are_one_terminal_named_by_the_first
    { "'+'" => '"+"', '"\\x2b"' => "'+'", "'\\''" => %("'"), '"\\\\n"' => "'\\\\n'" }.each do |first, second|
      assert_equal [first], quoted_terminals("start: #{first} A | #{second} B"), "#{first} and #{second}"
    end
  end

  def test_spellings_with_different_or_unknown_values_stay_apart
    [["'\\n'", '"\\n"'], ["\"\#{1}\"", "'\#{1}'"], ["'a'", "'b'"]].each do |names|
      assert_equal names, quoted_terminals("start: #{names[0]} A | #{names[1]} B")
    end
  end

  def test_actions_keep_their_text
    grammar = normalize("start: '+' { result = \"+\" } | \"+\" A")

    assert_equal ' result = "+" ', grammar.productions.filter_map(&:action).first.code
  end

  def test_an_imported_rule_keeps_its_include_chain
    Dir.mktmpdir("ibex-literals") do |directory|
      fragment = File.join(directory, "fragment.y")
      File.write(fragment, "fragment\nrule\noperator: \"+\"\nend\n")
      root = File.join(directory, "root.y")
      File.write(root, "class P\npragma extended\nimport \"fragment.y\"\nrule\nstart: A operator A | '+'\nend\n")
      grammar = Ibex::Normalizer.new(Ibex::Frontend::Resolver.new(root, mode: :extended).resolve).normalize

      assert_equal ['"+"'], quoted(grammar)
      operator = grammar.productions.find { |production| production.lhs == grammar.symbol("operator").id }
      assert_equal([File.realpath(fragment)], operator.expansion[:include_chain].map { |entry| entry[:file] })
    end
  end

  private

  def normalize(rule)
    Ibex::Normalizer.new(Ibex::Frontend::Parser.new("class P\nrule\n#{rule}\nend\n", file: "p.y").parse).normalize
  end

  def quoted_terminals(rule) = quoted(normalize(rule))

  def quoted(grammar) = grammar.symbols.map(&:name).grep(/\A['"]/)
end
