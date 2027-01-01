# frozen_string_literal: true

require_relative "test_helper"
require "tempfile"

class CLIGrammarTestsTest < Minitest::Test
  def test_runs_declared_tests_and_reports_tap_like_results
    with_grammar(<<~GRAMMAR) do |path|
      class CLITestParser
      pragma extended
      %test accept "ab"
      %test reject "a"
      rule
      start: 'a' 'b'
      end
      ---- inner
      def parse(source)
        @tokens = source.each_char.map { |character| [character, nil] }
        do_parse
      end
      def next_token = @tokens.shift || false
    GRAMMAR
      output = StringIO.new

      assert_equal 0, Ibex::CLI.start(["test", path], stdout: output, stderr: StringIO.new)
      assert_includes output.string, "ok 1 - accept"
      assert_includes output.string, "ok 2 - reject"
      assert_includes output.string, "2 tests, 0 failures"
    end
  end

  def test_returns_failure_for_a_mismatched_expectation
    with_grammar(<<~GRAMMAR) do |path|
      class CLIFailingTestParser
      pragma extended
      %test reject "a"
      rule
      start: 'a'
      end
      ---- inner
      def parse(source)
        @tokens = source.each_char.map { |character| [character, nil] }
        do_parse
      end
      def next_token = @tokens.shift || false
    GRAMMAR
      output = StringIO.new

      assert_equal 1, Ibex::CLI.start(["test", path], stdout: output, stderr: StringIO.new)
      assert_includes output.string, "not ok 1 - reject"
      assert_includes output.string, "parser accepted the input"
      assert_includes output.string, "1 tests, 1 failures"
    end
  end

  def test_a_rejected_input_shows_the_syntax_error
    source = "class P\npragma extended\ntoken A\nlexer\nA /a/\nend\n%test accept \"aa\"\nrule\ns: A\nend\n"
    with_grammar(source) do |path|
      _status, output = run_tests(path)

      assert_equal "not ok 1 - accept #{path}:7 (parser rejected the input)\n" \
                   "# (input):1:2: unexpected A; expected $eof (\"a\")\n# aa\n#  ^\n1 tests, 1 failures\n", output
    end
  end

  def test_an_exception_of_the_parser_is_reported_and_the_next_test_runs
    with_grammar(<<~GRAMMAR) do |path|
      class CLIRaisingTestParser
      pragma extended
      %test accept "stop"
      %test accept "a"
      rule
      start: 'a' | 'a'
      end
      ---- inner
      def parse(source)
        raise ArgumentError, "bad input" if source == "stop"

        @tokens = source.each_char.map { |character| [character, nil] }
        do_parse
      end
      def next_token = @tokens.shift || false
    GRAMMAR
      status, output = run_tests("--coverage=50", path)

      assert_equal 1, status
      assert_equal "not ok 1 - accept #{path}:3 (ArgumentError: bad input)", output.lines.first.chomp
      assert_includes output, "ok 2 - accept #{path}:4\n2 tests, 1 failures\n"
      assert_includes output, "production coverage: 1/2 (50.0%), required 50%"
    end
  end

  def test_options_select_the_mode_and_the_entries
    with_grammar("class CLIModeTestParser\nrule\nstart: 'a'?\nend\n") do |path|
      assert_includes run_tests(path).last, "EBNF suffixes require extended mode"
      assert_includes run_tests("--mode=extended", path).last, "grammar declares no %test cases"
    end
    entries = <<~GRAMMAR
      class CLIEntryTestParser
      pragma extended
      parser
        entries shared
      end
      start a b
      %test accept "a"
      rule
      a: 'a'
      b: 'b'
      end
      ---- inner
      def parse(source)
        @tokens = source.each_char.map { |character| [character, nil] }
        do_parse
      end
      def next_token = @tokens.shift || false
    GRAMMAR
    with_grammar(entries) do |path|
      assert_equal [0, ""], run_tests(path).values_at(0, 2)
      assert_includes run_tests("--entry-isolation", path).last, "selected :shared, cli requested :isolated"
    end
  end

  def test_rejects_arguments_that_it_cannot_use
    {
      ["--timeout=0", "a.y"] => "timeout", [] => "missing argument: Usage: ibex test [options] grammarfile",
      ["a.y", "b.y"] => "test accepts exactly one grammarfile"
    }.each do |arguments, message|
      status, output, errors = run_tests(*arguments)

      assert_equal [1, ""], [status, output]
      assert_includes errors, message
    end
  end

  def test_help_does_not_require_a_grammar
    output = StringIO.new

    assert_equal 0, Ibex::CLI.start(%w[test --help], stdout: output, stderr: StringIO.new)
    assert_includes output.string, "Usage: ibex test"
  end

  def test_explicit_alternate_algorithm_is_reported_as_noncanonical
    with_grammar(<<~GRAMMAR) do |path|
      class CLIAlternateTestParser
      pragma extended
      parser
        algorithm ielr
      end
      %test accept "a"
      rule
      start: 'a'
      end
      ---- inner
      def parse(source)
        @tokens = source.each_char.map { |character| [character, nil] }
        do_parse
      end
      def next_token = @tokens.shift || false
    GRAMMAR
      output = StringIO.new
      error = StringIO.new

      assert_equal 0, Ibex::CLI.start(["test", "--algorithm=lr1", path], stdout: output, stderr: error)
      assert_includes error.string, "parser.algorithm declared=ielr selected=lr1"
      assert_includes error.string, "canonical_generation=false"
    end
  end

  def test_checks_declared_tests_for_complete_production_coverage
    with_grammar(<<~GRAMMAR) do |path|
      class CLICoverageTestParser
      pragma extended
      %test accept "a"
      rule
      start: 'a' | 'b'
      end
      ---- inner
      def parse(source)
        @tokens = source.each_char.map { |character| [character, nil] }
        do_parse
      end
      def next_token = @tokens.shift || false
    GRAMMAR
      output = StringIO.new

      assert_equal 1, Ibex::CLI.start(
        ["test", "--coverage=100", path], stdout: output, stderr: StringIO.new
      )
      assert_includes output.string, "production coverage: 1/2 (50.0%), required 100%"
      assert_includes output.string, "missing production ids: 1\n  1: start -> 'b' (#{path}:"
      statuses = [50, 51].map do |minimum|
        Ibex::CLI.start(["test", "--coverage=#{minimum}", path], stdout: StringIO.new, stderr: StringIO.new)
      end
      assert_equal [0, 1], statuses
    end
  end

  def test_rejects_invalid_production_coverage_threshold
    error = StringIO.new

    assert_equal 1, Ibex::CLI.start(
      %w[test --coverage=0 missing.y], stdout: StringIO.new, stderr: error
    )
    assert_includes error.string, "coverage must be between 1 and 100"
  end

  private

  def run_tests(*arguments)
    output = StringIO.new
    errors = StringIO.new
    status = Ibex::CLI.start(["test", *arguments], stdout: output, stderr: errors)
    [status, output.string, errors.string]
  end

  def with_grammar(source)
    Tempfile.create(["grammar-tests", ".y"]) do |file|
      file.write(source)
      file.flush
      yield file.path
    end
  end
end
