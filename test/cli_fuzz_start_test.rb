# frozen_string_literal: true

require_relative "test_helper"
require "json"
require "json_schemer"
require "stringio"
require "tmpdir"

class CLIFuzzStartTest < Minitest::Test
  GRAMMAR = "class P\npragma extended\nstart first second\nrule\nfirst: A\nsecond: B\nend\n"
  TARGET = "#{RbConfig.ruby} -rjson -e exit(JSON.parse(STDIN.read)==[%q(A)])".freeze

  def test_fuzz_tests_the_selected_start_symbol
    Dir.mktmpdir("ibex-fuzz-start") do |directory|
      status, report = fuzz(directory)
      assert_equal [0, "first"], [status, report.fetch("start")]

      status, report = fuzz(directory, "--start=second")
      regression = JSON.parse(File.read(report.dig("mismatch", "regression", "path")))

      assert_equal [1, "second", %w[B]], [status, report.fetch("start"), report.dig("mismatch", "tokens")]
      assert_equal "second", regression.fetch("start")
      assert_schema("fuzz", report)
      assert_schema("fuzz-regression", regression)
    end
  end

  private

  def fuzz(directory, *options)
    path = File.join(directory, "grammar.y")
    File.write(path, GRAMMAR)
    output = StringIO.new
    status = Ibex::CLI.start(
      ["fuzz", "--count=1", *options, "--against=#{TARGET}", "--against-runtime=test",
       "--regression-dir=#{File.join(directory, 'regressions')}", path],
      stdout: output, stderr: StringIO.new
    )
    [status, JSON.parse(output.string)]
  end

  def assert_schema(name, document)
    schema = JSON.parse(File.binread(File.expand_path("../schema/#{name}-v1.schema.json", __dir__)))
    assert JSONSchemer.schema(schema).valid?(document)
  end
end
