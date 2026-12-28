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

  def test_help_and_another_document
    status, output, = invoke("--help")
    assert_equal [0, "Usage: ibex config [options] grammarfile\n"], [status, output.lines.first]

    automaton = File.expand_path("fixtures/ir/automaton.json", __dir__)
    assert_equal [1, "", "#{automaton}:1:1: expected grammar-ir input\n"], invoke("--from=grammar-ir", automaton)
  end

  private

  def invoke(*arguments)
    output = StringIO.new
    errors = StringIO.new
    status = Ibex::CLI.start(["config", *arguments], stdout: output, stderr: errors)
    [status, output.string, errors.string]
  end
end
