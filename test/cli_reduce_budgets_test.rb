# frozen_string_literal: true

require_relative "test_helper"
require "json"
require "json_schemer"
require "stringio"
require "tmpdir"

class CLIReduceBudgetsTest < Minitest::Test
  def test_reduce_reports_checker_timeout_as_budget_exhaustion
    Dir.mktmpdir("ibex-reduce-timeout") do |directory|
      input = File.join(directory, "tokens.json")
      checker = File.join(directory, "slow.rb")
      File.write(input, JSON.generate(["BAD"]))
      File.write(checker, "sleep 10\n")
      output = StringIO.new

      status = Ibex::CLI.start(
        ["reduce", "--command=#{RbConfig.ruby} #{checker}", "--timeout=1", input],
        stdout: output, stderr: StringIO.new
      )
      report = JSON.parse(output.string)

      assert_equal 2, status
      assert_equal "budget_exhausted", report.fetch("result")
      assert_equal "subprocess_timeout", report.dig("budget", "kind")
      assert_reduce_schema(report)
    end
  end

  def test_reduce_bounds_input_before_reading_the_complete_file
    Dir.mktmpdir("ibex-reduce-input-budget") do |directory|
      input = File.join(directory, "tokens.json")
      File.write(input, JSON.generate(["BAD"]))
      output = StringIO.new

      status = Ibex::CLI.start(
        ["reduce", "--command=#{RbConfig.ruby} -e 'exit 1'", "--max-input-bytes=1", input],
        stdout: output, stderr: StringIO.new
      )
      report = JSON.parse(output.string)

      assert_equal 2, status
      assert_equal "input_bytes", report.dig("budget", "kind")
      assert_reduce_schema(report)
    end
  end

  def test_reduce_line_mode_can_minimize_a_failing_grammar_fragment
    Dir.mktmpdir("ibex-reduce-lines") do |directory|
      input = File.join(directory, "grammar.y")
      checker = File.join(directory, "checker.rb")
      File.write(input, "header\nBAD_RULE\nfooter\n")
      File.write(checker, "exit(STDIN.read.include?('BAD_RULE') ? 1 : 0)\n")
      output = StringIO.new

      status = Ibex::CLI.start(
        ["reduce", "--mode=lines", "--command=#{RbConfig.ruby} #{checker}", input],
        stdout: output, stderr: StringIO.new
      )
      report = JSON.parse(output.string)

      assert_equal 0, status
      assert_equal ["BAD_RULE\n"], report.fetch("minimized")
      assert_reduce_schema(report)
    end
  end

  def test_reduce_line_mode_keeps_characters_and_rejects_invalid_utf8
    Dir.mktmpdir("ibex-reduce-utf8") do |directory|
      input = File.join(directory, "input.txt")
      checker = File.join(directory, "checker.rb")
      File.write(checker, "exit(STDIN.binmode.read.include?('BAD') ? 1 : 0)\n")
      arguments = ["reduce", "--mode=lines", "--command=#{RbConfig.ruby} #{checker}", input]

      File.binwrite(input, "é\nBAD ü\r\nあ\n")
      output = StringIO.new
      assert_equal 0, Ibex::CLI.start(arguments, stdout: output, stderr: StringIO.new)
      report = JSON.parse(output.string)
      assert_equal ["BAD ü\r\n"], report.fetch("minimized")
      assert_reduce_schema(report)

      File.binwrite(input, "a\nBAD \xFF\n")
      errors = StringIO.new
      assert_equal 1, Ibex::CLI.start(arguments, stdout: StringIO.new, stderr: errors)
      assert_equal "(reduce):1:1: input is not valid UTF-8; use --mode=bytes\n", errors.string
    end
  end

  def test_reduce_an_empty_input
    Dir.mktmpdir("ibex-reduce-empty") do |directory|
      input = File.join(directory, "empty")
      File.write(input, "")
      %w[lines bytes].each do |mode|
        output = StringIO.new
        arguments = ["reduce", "--mode=#{mode}", "--command=#{RbConfig.ruby} -e 'exit 1'", input]

        assert_equal 0, Ibex::CLI.start(arguments, stdout: output, stderr: StringIO.new)
        report = JSON.parse(output.string)
        assert_equal [], report.fetch("minimized")
        assert_reduce_schema(report)
      end
    end
  end

  def test_reduce_distinguishes_incomplete_minimization_from_a_complete_result
    Dir.mktmpdir("ibex-reduce-trial-budget") do |directory|
      input = File.join(directory, "tokens.json")
      File.write(input, JSON.generate(%w[one two BAD]))
      output = StringIO.new

      status = Ibex::CLI.start(
        ["reduce", "--command=#{RbConfig.ruby} -e 'exit 1'", "--max-trials=1", input],
        stdout: output, stderr: StringIO.new
      )
      report = JSON.parse(output.string)

      assert_equal 2, status
      assert_equal "incomplete", report.fetch("result")
      assert_equal false, report.fetch("complete")
      assert_equal 1, report.fetch("trials")
      assert_reduce_schema(report)
    end
  end

  def test_reduce_rejects_input_and_commands_that_it_cannot_use
    Dir.mktmpdir("ibex-reduce-rejected") do |directory|
      input = File.join(directory, "tokens.json")
      failing = "--command=#{RbConfig.ruby} -e 'exit 1'"
      {
        ["{}", failing] => "(reduce):1:1: token input must be a JSON array",
        ["[1]", failing] => "(reduce):1:1: every token must be a string",
        ["[\"BAD\"]", "--command="] => "invalid argument: --command must not be empty",
        ["[\"BAD\"]", "--format=text"] => "missing argument: --command",
        ["[\"BAD\"]", "--command=#{RbConfig.ruby} -e 'Process.kill(:KILL, $$)'"] =>
          "(reduce):1:1: checker terminated by signal 9"
      }.each do |(source, option), message|
        next if Gem.win_platform? && message.include?("signal")

        File.write(input, source)
        errors = StringIO.new
        status = Ibex::CLI.start(["reduce", option, input], stdout: StringIO.new, stderr: errors)

        assert_equal [1, message], [status, errors.string.chomp]
      end
    end
  end

  def test_reduce_names_the_modes_for_an_input_that_is_not_json
    Dir.mktmpdir("ibex-reduce-text") do |directory|
      input = File.join(directory, "program.txt")
      File.write(input, "1 + 2\n")
      errors = StringIO.new

      assert_equal 1, Ibex::CLI.start(["reduce", "--command=false", input], stdout: StringIO.new, stderr: errors)
      assert_includes errors.string, "(reduce):1:1: invalid token JSON; use --mode=lines or --mode=bytes for text: "
    end
  end

  def test_reduce_accepts_an_input_and_an_output_as_large_as_their_limits
    Dir.mktmpdir("ibex-reduce-limits") do |directory|
      input = File.join(directory, "tokens.json")
      File.write(input, "[\"A\"]")
      output = StringIO.new
      command = "--command=#{RbConfig.ruby} -e 'print 123; exit 1'"
      run = lambda do |bytes|
        output.truncate(output.rewind)
        Ibex::CLI.start(["reduce", command, "--max-input-bytes=5", "--max-output-bytes=#{bytes}", input],
                        stdout: output, stderr: StringIO.new)
      end

      assert_equal 0, run.call(3)
      assert_equal 2, run.call(2)
      budget = JSON.parse(output.string).fetch("budget")
      assert_equal ["subprocess_output", 1], [budget.fetch("kind"), budget.fetch("trials")]
    end
  end

  private

  def assert_reduce_schema(report)
    schema_path = File.expand_path("../schema/reduce-v2.schema.json", __dir__)
    schema = JSON.parse(File.binread(schema_path))
    assert_empty JSONSchemer.schema(schema).validate(report).to_a
  end
end
