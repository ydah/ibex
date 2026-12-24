# frozen_string_literal: true

require_relative "test_helper"
require "json"
require "json_schemer"
require "stringio"
require "tmpdir"

class CLIFuzzAlgorithmsTest < Minitest::Test
  SCHEMA = File.expand_path("../schema/fuzz-v1.schema.json", __dir__)

  def test_compares_only_the_listed_algorithms
    status, output, = fuzz("--count=2", "--algorithms=lalr,slr")
    report = JSON.parse(output)

    assert_equal 0, status
    assert_equal %w[lalr slr], report.fetch("algorithms")
    assert_empty JSONSchemer.schema(JSON.parse(File.read(SCHEMA))).validate(report).to_a
  end

  def test_rejects_unknown_and_empty_algorithm_names
    ["lalr,glr", "lalr,", ""].each do |value|
      status, output, error = fuzz("--algorithms=#{value}")

      assert_equal 1, status
      assert_empty output
      assert_includes error, "--algorithms must list one or more of slr, lalr, ielr, lr1"
    end
  end

  private

  def fuzz(*arguments)
    Dir.mktmpdir("ibex-fuzz") do |directory|
      path = File.join(directory, "grammar.y")
      File.write(path, "class FuzzCLI\nrule\nstart: ITEM | ITEM ',' start\nend\n")
      output = StringIO.new
      error = StringIO.new
      status = Ibex::CLI.start(["fuzz", *arguments, path], stdout: output, stderr: error)
      [status, output.string, error.string]
    end
  end
end
