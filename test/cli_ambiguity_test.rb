# frozen_string_literal: true

require_relative "test_helper"
require "json"
require "stringio"
require "tmpdir"

class CLIAmbiguityTest < Minitest::Test
  AMBIGUOUS = <<~GRAMMAR
    class Ambiguous
    token IF THEN ELSE ID
    expect 1
    rule
    statement: IF expression THEN statement
             | IF expression THEN statement ELSE statement
             | ID
    expression: ID
    end
  GRAMMAR

  UNAMBIGUOUS = <<~GRAMMAR
    class Unambiguous
    token VALUE
    rule
    start: VALUE
    end
  GRAMMAR

  LALR_ONLY_CONFLICT = <<~GRAMMAR
    class LalrOnly
    rule
    start: first 'a' 'd'
         | second 'b' 'd'
         | first 'b' 'e'
         | second 'a' 'e'
    first: 'c'
    second: 'c'
    end
  GRAMMAR

  def test_reports_an_ambiguous_sentence_and_fails_the_check
    with_grammar(AMBIGUOUS) do |path|
      result = invoke(["check", "--ambiguity", path])

      assert_equal 1, result.fetch(:status)
      assert_includes result.fetch(:stdout), "Result: ambiguous"
      assert_includes result.fetch(:stdout), "IF ID THEN IF ID THEN ID ELSE ID"
      assert_empty result.fetch(:stderr)
    end
  end

  def test_unresolved_accepts_a_grammar_whose_conflicts_precedence_resolves
    source = "class P\nprechigh\n  left '+'\npreclow\nrule\nexpr: expr '+' expr | NUM\nend\n"
    with_grammar(source) do |path|
      assert_equal 1, invoke(["check", "--ambiguity", path]).fetch(:status)

      result = invoke(["check", "--ambiguity", "--unresolved", "--format=json", path])
      document = JSON.parse(result.fetch(:stdout))

      assert_equal 0, result.fetch(:status)
      assert_equal true, document.fetch("unresolved")
      assert_empty document.fetch("conflicts")
    end
    with_grammar(AMBIGUOUS) do |path|
      assert_equal 1, invoke(["check", "--ambiguity", "--unresolved", path]).fetch(:status)
    end
  end

  def test_succeeds_when_no_ambiguity_is_found_within_the_bounds
    with_grammar(UNAMBIGUOUS) do |path|
      result = invoke(["check", "--ambiguity", path])

      assert_equal 0, result.fetch(:status)
      assert_includes result.fetch(:stdout), "Result: no_ambiguity_found_within_bounds"
      assert_includes result.fetch(:stdout), "Conflicts: 0"
    end
  end

  def test_compares_a_shift_with_every_reduction_of_the_same_token
    source = "class Rivals\nrule\ns: Y |  | a a Z\na: Z | Y s\nend\n"
    with_grammar(source) do |path|
      result = invoke(["check", "--ambiguity", "--max-tokens=5", path])

      assert_equal 1, result.fetch(:status)
      assert_includes result.fetch(:stdout), "Sentence: Y Y Y Z"
    end
  end

  def test_configuration_exhaustion_is_distinct_and_machine_readable
    with_grammar(AMBIGUOUS) do |path|
      result = invoke(
        ["check", "--ambiguity", "--max-configurations=1", "--format=json", path]
      )
      document = JSON.parse(result.fetch(:stdout))

      assert_equal 2, result.fetch(:status)
      assert_equal "ambiguity", document.fetch("ibex_check")
      assert_equal "inconclusive", document.fetch("status")
      assert_equal 1, document.dig("search", "max_configurations")
      assert_operator document.dig("summary", "configuration_budget_exhausted"), :>, 0
      complete_entries = document.fetch("conflicts").all? { |entry| entry.key?("explored_configurations") }
      assert complete_entries
    end
  end

  def test_a_nonunifying_lalr_conflict_is_not_reported_as_ambiguity
    with_grammar(LALR_ONLY_CONFLICT) do |path|
      result = invoke(["check", "--ambiguity", "--format=json", path])
      document = JSON.parse(result.fetch(:stdout))

      assert_equal 0, result.fetch(:status)
      assert_equal "no_ambiguity_found_within_bounds", document.fetch("status")
      assert_operator document.dig("summary", "conflicts"), :>, 0
      assert_equal 0, document.dig("summary", "ambiguous")
    end
  end

  def test_construction_options_choose_the_conflicts_to_check
    with_grammar("class P\nrule\ns: A x D | B y D | A y E | B x E\nx: C\ny: C\nend\n") do |path|
      assert_equal 0, conflicts(path, "--algorithm=lr1")
      assert_operator conflicts(path, "--algorithm=lalr"), :positive?
    end
    with_grammar("class P\nstart s t\nrule\ns: e\nt: e\ne: e e | N\nend\n") do |path|
      assert_equal 1, conflicts(path, "--mode=extended")
      assert_equal 2, conflicts(path, "--mode=extended", "--entry-isolation")
      assert_includes invoke(["check", "--ambiguity", path]).fetch(:stderr), "require extended mode"
    end
  end

  def test_help
    result = invoke(["check", "--help"])

    assert_equal 0, result.fetch(:status)
    assert result.fetch(:stdout).start_with?("Usage: ibex check --ambiguity [options] grammarfile\n")
  end

  def test_requires_the_mode_and_positive_budgets
    missing = invoke(["check"])
    assert_equal 1, missing.fetch(:status)
    assert_equal "(cli):1:1: check command requires --ambiguity\n", missing.fetch(:stderr)

    %w[--max-tokens=0 --max-configurations=-1].each do |option|
      result = invoke(["check", "--ambiguity", option])
      assert_equal 1, result.fetch(:status)
      assert_match(/must be positive/, result.fetch(:stderr))
    end
  end

  private

  def conflicts(path, *options)
    output = invoke(["check", "--ambiguity", "--format=json", *options, path]).fetch(:stdout)
    JSON.parse(output).dig("summary", "conflicts")
  end

  def with_grammar(source)
    Dir.mktmpdir("ibex-ambiguity") do |directory|
      path = File.join(directory, "grammar.y")
      File.binwrite(path, source)
      yield path
    end
  end

  def invoke(arguments)
    stdout = StringIO.new
    stderr = StringIO.new
    status = Ibex::CLI.start(arguments, stdout: stdout, stderr: stderr)
    { status: status, stdout: stdout.string, stderr: stderr.string }
  end
end
