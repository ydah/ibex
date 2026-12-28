# frozen_string_literal: true

require_relative "test_helper"
require "json"
require "rbconfig"
require "shellwords"
require "stringio"
require "tmpdir"

# Compares a grammar with another program, which reads tokens as JSON and accepts them with status 0.
class CLIFuzzAgainstTest < Minitest::Test
  GRAMMAR = "class F\ntoken M N\nrule\ns: M | s M\nend\n"
  WARNING = "f.y:2:1: warning: unused terminal N\n"

  def test_a_difference_as_text
    regression = File.join("saved", "fuzz-seed-7-")
    status, output, errors, saved = fuzz("exit 1", "--seed=7", "--format=text", "--regression-dir=saved")

    assert_equal [1, ""], [status, errors]
    assert_equal ["result=difference", 'kind=generated tokens=["M", "M"]', 'minimized=["M"] reduction_complete=true',
                  "regression=#{saved.first}", "target_runtime=other 1.0"], output.lines(chomp: true).first(5)
    assert_equal 1, saved.length
    assert saved.first.start_with?(regression)
  end

  def test_a_difference_without_a_saved_file
    status, output, _errors, saved = fuzz("exit 1", "--format=text", "--no-save-regression")

    assert_equal [1, []], [status, saved]
    refute_includes output, "regression="
  end

  def test_the_target_reads_the_tokens
    program = "require 'json'; tokens = JSON.parse(STDIN.read); exit(tokens.any? && tokens.uniq == ['M'])"
    status, output, _errors, saved = fuzz(program)

    report = JSON.parse(output)
    assert_equal [0, "no_difference_within_bounds", []], [status, report["result"], saved]
    assert_equal "other 1.0", report.dig("external", "target_runtime")
  end

  def test_a_target_that_fails_names_the_input
    { "warn 12; puts 13; exit 2" => "(exit 2): 12\n", "puts 13; exit 3" => "(exit 3): 13\n",
      "Process.kill(:KILL, Process.pid); sleep" => "(signal 9): \n" }.each do |program, reason|
      status, output, errors, saved = fuzz(program)

      assert_equal [1, "", []], [status, output, saved]
      assert_match(/\A\(fuzz\):1:1: external target did not exit with 0 or 1 for \["M"(?:,"M")*\] /, errors)
      assert errors.end_with?(reason), errors
    end
  end

  def test_the_warnings_are_selected
    assert_equal WARNING, fuzz("exit 0", "--warnings=all")[2]
    assert_equal [1, "", WARNING.sub("warning", "warning treated as error")],
                 fuzz("exit 0", "--warnings=error").first(3)
  end

  private

  def fuzz(program, *options)
    output = StringIO.new
    errors = StringIO.new
    Dir.mktmpdir("ibex-against") do |directory|
      Dir.chdir(directory) do
        File.write("f.y", GRAMMAR)
        target = ["--against=#{Shellwords.join([RbConfig.ruby, '-e', program])}", "--against-runtime=other 1.0"]
        status = Ibex::CLI.start(["fuzz", "--count=3", *target, *options, "f.y"], stdout: output, stderr: errors)
        [status, output.string, errors.string, Dir["**/*.json"]]
      end
    end
  end
end
