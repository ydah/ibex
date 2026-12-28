# frozen_string_literal: true

require_relative "test_helper"
require "stringio"
require "tmpdir"

class CLIConfigOptionsTest < Minitest::Test
  def test_each_option_is_reported_as_a_command_line_value
    values = { "actions.omit_calls" => false, "cst.trivia" => "balanced", "parser.algorithm" => "lr1",
               "parser.entries" => "isolated", "parser.superclass" => "Base" }
    options = %w[--no-omit-actions --cst-trivia=balanced --algorithm=lr1 --entry-isolation --superclass=Base]
    Dir.mktmpdir("ibex-config") do |directory|
      path = File.join(directory, "grammar.y")
      File.write(path, "class P\nrule\nstart: TOKEN\nend\n")
      document = JSON.parse(invoke("--format=json", *options, path)[1])
      reported = document.fetch("configuration").select { |entry| entry.dig("origin", "kind") == "cli" }

      assert_equal(values, reported.to_h { |entry| entry.fetch_values("key", "value") })
    end
  end

  def test_a_grammar_and_its_document_give_the_same_values
    parser = "parser\n  algorithm ielr\n  entries isolated\n  cst_trivia balanced\nend\n"
    { "class P\n" => %w[],
      "class P < Base\n" => %w[parser.superclass],
      "class P\noptions no_omit_action_call\noptions omit_action_call\n" => %w[actions.omit_calls],
      "class P\noptions omit_action_call\noptions no_omit_action_call\n" => %w[actions.omit_calls],
      "class P\npragma extended\npragma cst\n#{parser}start s t\n" =>
        %w[cst.trivia grammar.mode parser.algorithm parser.entries] }.each do |header, declared|
      source, document = reports("#{header}rule\ns: A\nt: A\nend\n")
      # Grammar IR records the effective value of an option that the grammar leaves out.
      document["actions.omit_calls"][0] = nil unless declared.include?("actions.omit_calls")

      assert_equal source.transform_values(&:first), document.transform_values(&:first), header
      assert_equal declared, source.select { |_, (_, origin)| origin == "grammar" }.keys, header
      assert_empty declared - document.select { |_, (_, origin)| origin == "grammar" }.keys, header
    end
  end

  def test_help_and_another_document
    status, output, = invoke("--help")
    assert_equal [0, "Usage: ibex config [options] grammarfile\n"], [status, output.lines.first]

    automaton = File.expand_path("fixtures/ir/automaton.json", __dir__)
    assert_equal [1, "", "#{automaton}:1:1: expected grammar-ir input\n"], invoke("--from=grammar-ir", automaton)
  end

  private

  # The value and the origin of each key, read from the grammar and from its Grammar IR.
  def reports(source)
    Dir.mktmpdir("ibex-config") do |directory|
      grammar, document = %w[g.y g.json].map { |name| File.join(directory, name) }
      File.write(grammar, source)
      Ibex::CLI.start(["--emit=grammar-ir", "-o", document, grammar], stdout: StringIO.new, stderr: StringIO.new)
      [[grammar], ["--from=grammar-ir", document]].map do |arguments|
        JSON.parse(invoke("--format=json", *arguments)[1]).fetch("configuration").to_h do |entry|
          [entry["key"], [entry["value"], entry.dig("origin", "kind")]]
        end
      end
    end
  end

  def invoke(*arguments)
    output = StringIO.new
    errors = StringIO.new
    status = Ibex::CLI.start(["config", *arguments], stdout: output, stderr: errors)
    [status, output.string, errors.string]
  end
end
