# frozen_string_literal: true

require_relative "test_helper"
require "json"
require "json_schemer"
require "stringio"
require "tmpdir"

class CLIFuzzStartTest < Minitest::Test
  GRAMMAR = "class P\npragma extended\nstart first second\nrule\nfirst: A\nsecond: B\nend\n"
  TARGET = "#{RbConfig.ruby} -e exit(STDIN.read.scan(/[A-Z]+/)==%w[A])".freeze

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

  def test_a_regression_never_replaces_a_link
    Dir.mktmpdir("ibex-fuzz-link") do |directory|
      _, report = fuzz(directory, "--start=second")
      path = report.dig("mismatch", "regression", "path")
      content = File.binread(path)
      assert_match(/\Afuzz-seed-0-\h{16}\.json\z/, File.basename(path))
      assert_equal 0, JSON.parse(content).fetch("seed")
      assert_equal 1, fuzz(directory, "--start=second").first

      File.link(path, "#{directory}/other.json")
      assert_includes refused(directory), "refuses symlinks and files with multiple hard links"
      File.delete(path)
      File.symlink("#{directory}/missing.json", path)
      assert_includes refused(directory), "refuses symlinks and files with multiple hard links"
      assert_equal [content, false], [File.binread("#{directory}/other.json"), File.exist?("#{directory}/missing.json")]
    end
  end

  def test_the_text_report_names_the_start_symbol
    Dir.mktmpdir("ibex-fuzz-text") do |directory|
      assert_includes run_fuzz(directory, "--format=text", "--start=second")[1].lines, "start=second\n"
    end
  end

  private

  def fuzz(directory, *options)
    status, output, = run_fuzz(directory, *options)
    [status, JSON.parse(output)]
  end

  def refused(directory)
    status, output, errors = run_fuzz(directory, "--start=second")
    assert_equal [1, ""], [status, output]
    errors
  end

  def run_fuzz(directory, *options)
    path = File.join(directory, "grammar.y")
    File.write(path, GRAMMAR)
    output = StringIO.new
    errors = StringIO.new
    status = Ibex::CLI.start(
      ["fuzz", "--count=1", *options, "--against=#{TARGET}", "--against-runtime=test",
       "--regression-dir=#{File.join(directory, 'regressions')}", path],
      stdout: output, stderr: errors
    )
    [status, output.string, errors.string]
  end

  def assert_schema(name, document)
    schema = JSON.parse(File.binread(File.expand_path("../schema/#{name}-v1.schema.json", __dir__)))
    assert JSONSchemer.schema(schema).valid?(document)
  end
end
