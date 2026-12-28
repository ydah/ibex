# frozen_string_literal: true

require_relative "test_helper"
require "json"
require "stringio"
require "tmpdir"

# The analysis commands must build the automaton that the options and the grammar ask for.
class CLIAnalysisConstructionTest < Minitest::Test
  RULES = "rule\ns: A x C | B x D | A y D | t\nt: E s | B y C\nx: E\ny: E\nend\n"

  def test_the_metrics_describe_the_requested_automaton
    counts = %w[lalr ielr lr1 slr].flat_map do |algorithm|
      [false, true].map do |isolated|
        expected = automaton_size(algorithm, isolated)
        by_option = metrics(source(algorithm: nil, isolated: isolated), "--algorithm=#{algorithm}")
        by_grammar = metrics(source(algorithm: algorithm, isolated: isolated))

        assert_equal [expected, expected], [by_option, by_grammar], [algorithm, isolated].inspect
        expected
      end
    end
    assert_equal 4, counts.uniq.length, counts.inspect
  end

  def test_an_option_that_contradicts_the_document_is_rejected
    Dir.mktmpdir("ibex-analysis") do |directory|
      path = File.join(directory, "automaton.json")
      File.write(path, Ibex::IR::Serialize.dump(automaton("lalr", false)))
      assert_equal [0, ""], run_metrics(path).values_at(0, 2)
      assert_equal [1, "(cli):1:1: --algorithm cannot be combined with Automaton IR analysis input\n"],
                   run_metrics("--algorithm=lr1", path).values_at(0, 2)
    end
  end

  private

  def source(algorithm:, isolated:)
    settings = { "algorithm" => algorithm, "entries" => ("isolated" if isolated) }.compact
    contract = "parser\n#{settings.map { |name, value| "  #{name} #{value}\n" }.join}end\n" if settings.any?
    "class P\npragma extended\n#{contract}start s t\n#{RULES}"
  end

  def automaton(algorithm, isolated)
    ast = Ibex::Frontend::Parser.new(source(algorithm: nil, isolated: false), file: "g.y").parse
    Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize, algorithm: algorithm.to_sym,
                                                                 entry_isolation: isolated).build
  end

  def automaton_size(algorithm, isolated)
    value = automaton(algorithm, isolated)
    [value.states.length, *value.conflict_summary.values_at(:sr, :rr)]
  end

  def metrics(source, *options)
    Dir.mktmpdir("ibex-analysis") do |directory|
      path = File.join(directory, "g.y")
      File.write(path, source)
      status, output, errors = run_metrics(*options, path)
      assert_equal [0, ""], [status, errors]
      report = JSON.parse(output).fetch("automaton")
      [report.fetch("states"), *report.fetch("conflicts").fetch_values("shift_reduce", "reduce_reduce")]
    end
  end

  def run_metrics(*arguments)
    output = StringIO.new
    errors = StringIO.new
    [Ibex::CLI.start(["metrics", *arguments], stdout: output, stderr: errors), output.string, errors.string]
  end
end
