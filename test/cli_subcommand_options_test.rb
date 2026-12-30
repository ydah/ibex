# frozen_string_literal: true

require_relative "test_helper"
require "json"
require "stringio"
require "tmpdir"

# Each option must reach the command, and a value that it cannot use must be rejected with the reason.
class CLISubcommandOptionsTest < Minitest::Test
  GRAMMAR = "class A\ntoken UNUSED\nrule\ns: s '+' s | N\nend\n"
  LIMITS = {
    "fuzz" => %w[count max-tokens max-depth max-expansions max-actions max-stack against-timeout against-max-output
                 max-reduction-trials],
    "samples" => %w[count max-tokens max-depth max-expansions],
    "equiv" => %w[samples max-tokens max-configurations max-actions max-stack],
    "fix" => %w[max-candidates max-builds equiv-samples equiv-max-tokens equiv-max-configurations verify-max-states
                verify-max-items],
    "verify" => %w[max-states max-items], "debug" => %w[max-steps max-stack], "test" => %w[timeout],
    "reduce" => %w[max-trials timeout max-output-bytes max-input-bytes]
  }.freeze
  REJECTED = {
    ["fuzz", "--path-length=3"] => "--path-length must be 1 or 2",
    ["import", "bison", "--max-rules=0"] => "--max-rules must be positive",
    ["migrate-harness", "--samples=0"] => "--samples must be positive",
    ["migrate-harness", "--invalid=0"] => "--invalid must be positive",
    ["samples", "--path-length=3"] => "--path-length must be 1 or 2",
    ["fuzz", "--against-runtime="] => "--against-runtime must not be empty",
    ["fuzz", "--regression-dir="] => "--regression-dir must not be empty",
    ["fix", "--state=-1"] => "--state must be nonnegative",
    ["fix", "--conflict-index=-1"] => "--conflict-index must be nonnegative",
    ["impact", "--depth=-1"] => "--depth must be non-negative",
    ["equiv", "--map=s"] => "--map must be OLD=NEW",
    ["equiv", "--map==s"] => "--map must be OLD=NEW",
    ["equiv", "--map=s="] => "--map must be OLD=NEW",
    ["impact", "--kind="] => "--kind must name at least one kind",
    ["impact", "--kind=first,later"] => "unknown impact kind :later",
    ["impact", "--fail-on=later"] => 'unknown --fail-on value "later"',
    ["coverage", "check", "--min-states=100.5"] => "--min-states must be between 0 and 100",
    ["coverage", "check", "--min-productions=-1"] => "--min-productions must be between 0 and 100"
  }.freeze
  OPERANDS = {
    %w[diff g.y] => "(diff):1:1: diff requires exactly two grammar or IR files",
    %w[metrics g.y g.y] => "(metrics):1:1: metrics requires exactly one grammar or IR file",
    %w[explain] => "(cli):1:1: grammar file is required",
    %w[equiv g.y] => "(equiv):1:1: equiv requires exactly two grammar or IR files",
    %w[fix] => "(fix):1:1: fix requires exactly one grammar source file",
    %w[impact] => "(impact):1:1: impact requires one grammar or two grammar files",
    %w[impact g.y] => "(impact):1:1: one-version impact requires --symbol",
    %w[verify] => "(verify):1:1: verify requires exactly one Automaton IR or grammar file",
    %w[coverage merge] => "(cli):1:1: coverage merge requires at least one input",
    %w[fuzz g.y --against=true] =>
      "invalid argument: --against requires --against-runtime so the comparison target is reproducible",
    %w[fuzz g.y --against-runtime=r1] => "invalid argument: --against-runtime requires --against",
    %w[fuzz g.y --against= --against-runtime=r1] => "invalid argument: --against command must not be empty",
    %w[import bison] => "(bison-import):1:1: import bison requires exactly one source file",
    %w[import yacc g.y] => "(bison-import):1:1: import requires the `bison` format",
    %w[fmt --check -] => "(cli):1:1: fmt --check and --write require file inputs",
    %w[fmt] => "(cli):1:1: fmt requires at least one grammar file",
    %w[fmt --diff - -] => "(cli):1:1: fmt standard input may be specified only once",
    %w[verify missing.json] => "No such file or directory - missing.json",
    %w[fmt missing.y] => "No such file or directory - missing.y"
  }.freeze

  def test_a_limit_must_be_positive
    LIMITS.each do |command, names|
      names.each do |name|
        [0, -1].each do |value|
          assert_rejected "invalid argument: --#{name}=#{value} (--#{name} must be positive)",
                          command, "--#{name}=#{value}", "g.y"
        end
      end
    end
  end

  def test_other_values_are_rejected_with_the_reason
    REJECTED.each do |arguments, reason|
      assert_rejected "invalid argument: #{arguments.last} (#{reason})", *arguments, "g.y"
    end
  end

  def test_operands_that_do_not_fit_are_rejected
    OPERANDS.each { |arguments, message| assert_rejected message, *arguments }
  end

  def test_a_value_outside_a_fixed_list_is_rejected_with_the_list
    {
      %w[--algorithm=lalrr g.y] => "--algorithm=lalrr (use slr, lalr, ielr, lr1)",
      %w[g.y --table fast] => "--table fast (use plain, compact)",
      %w[explain g.y --format=yaml] => "--format=yaml (use text, json)",
      %w[samples g.y --count=x] => "--count=x"
    }.each { |arguments, detail| assert_rejected "invalid argument: #{detail}", *arguments }
  end

  def test_a_misspelled_command_is_rejected_with_a_similar_one
    [%w[explian g.y], %w[explian g.y --format=json], %w[explian]].each do |arguments|
      assert_rejected "(cli):1:1: unknown command explian; did you mean explain?", *arguments
    end
    [%w[unlike g.y], %w[unlike --help], %w[help unlike]].each do |arguments|
      assert_rejected "(cli):1:1: unknown command unlike; run ibex help for the list", *arguments
    end
    assert_rejected "(cli):1:1: only one grammar file may be specified", "g.y", "g.y"
    assert_match(/\Aunlike:1:1: cannot read root grammar/, invoke("unlike", "-C")[2])
    assert_match(/\Atest.y:1:1: cannot read root grammar/, invoke("test.y")[2])
    Dir.mktmpdir do |directory|
      Dir.chdir(directory) do
        File.write("explian", "class A\nrule\ns: N\nend\n")

        assert_equal 0, Ibex::CLI.start(%w[explian], stdout: StringIO.new, stderr: StringIO.new)
      end
    end
  end

  def test_a_failed_generation_names_its_stage_once
    assert_match(/^\(generation\):1:1: output target is not a regular file: /, invoke("g.y", "-o", ".")[2])
  end

  def test_limits_reach_the_search
    bounds = { max_tokens: 9, max_depth: 5, max_expansions: 600, max_actions: 900, max_stack: 80 }
    options = bounds.map { |name, value| "--#{name.to_s.tr('_', '-')}=#{value}" }
    report = report_of("fuzz", "--count=4", "--seed=3", "--path-length=1", *options, "g.y")
    assert_equal [{ sentences: 4, **bounds }, 3, 1], report.values_at(:bounds, :seed, :path_length)

    bounds = { seed: 7, max_tokens: 5, max_configurations: 77, max_actions: 66, max_stack: 55 }
    options = bounds.map { |name, value| "--#{name.to_s.tr('_', '-')}=#{value}" }
    assert_equal({ sample_count: 9, **bounds }, report_of("equiv", "--samples=9", *options, "g.y", "g.y")[:bounds])
  end

  def test_the_mode_applies_to_both_grammars
    Dir.mktmpdir do |directory|
      paths = { "plain.y" => "class A\nrule\ns: M\nend\n", "optional.y" => "class A\nrule\ns: N? M\nend\n" }
              .map { |name, source| File.join(directory, name).tap { |path| File.write(path, source) } }
      %w[diff equiv impact].product([paths, paths.reverse]).each do |command, operands|
        output = StringIO.new
        errors = StringIO.new
        Ibex::CLI.start([command, "--mode=extended", *operands], stdout: output, stderr: errors)
        assert_equal "", errors.string, [command, operands].inspect
        assert_equal command, JSON.parse(output.string)["ibex_report"]
      end
    end
  end

  def test_text_reports
    assert_equal "result=no_difference_within_bounds\nBounded search is not a proof of equivalence.\n",
                 invoke("equiv", "--format=text", "g.y", "g.y")[1]
    assert_equal "impact mode=potential symbols=1 affected_states=5\n",
                 invoke("impact", "--format=text", "--symbol=s", "g.y")[1]
    assert_equal ["result=proposals_found proposals=1\n", "FX001 declare right precedence for '+'\n",
                  "Bounded search is not a proof of equivalence.\n"],
                 invoke("fix", "--format=text", "g.y")[1].lines.grep_v(/\A(?:rejected|advice): /)
    assert_match(/\Aresult=no_difference_within_bounds\nseed=3 bounds=.*\n.*not a proof of equivalence\n\z/,
                 invoke("fuzz", "--format=text", "--seed=3", "--count=2", "g.y")[1])
    assert_equal [0, "result=valid algorithm=lalr1\n", ""], invoke("verify", "--format=text", "g.y")
  end

  def test_a_verification_without_enough_budget_uses_the_chosen_format
    assert_equal [2, "result=budget_exhausted\n" \
                     "verification incomplete: (verify):1:1: reference collection exceeds 2 items\n", ""],
                 invoke("verify", "--format=text", "--max-items=2", "g.y")
    status, output = invoke("verify", "--max-items=2", "g.y")
    assert_equal [2, "budget_exhausted"], [status, JSON.parse(output).fetch("result")]
  end

  private

  def assert_rejected(message, *arguments)
    assert_equal [1, "", "#{message}\n"], invoke(*arguments), arguments.join(" ")
  end

  def report_of(*arguments)
    JSON.parse(invoke(*arguments)[1], symbolize_names: true)
  end

  def invoke(*arguments)
    output = StringIO.new
    errors = StringIO.new
    status = Dir.mktmpdir("ibex-options") do |directory|
      Dir.chdir(directory) do
        File.write("g.y", GRAMMAR)
        Ibex::CLI.start(arguments, stdout: output, stderr: errors)
      end
    end
    [status, output.string, errors.string]
  end
end
