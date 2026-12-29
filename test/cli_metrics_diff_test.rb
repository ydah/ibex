# frozen_string_literal: true

require_relative "test_helper"
require "json_schemer"
require "stringio"
require "tmpdir"

class CLIMetricsDiffTest < Minitest::Test
  def test_analysis_help_does_not_require_inputs
    %w[diff metrics].each do |command|
      output = StringIO.new

      assert_equal 0, Ibex::CLI.start([command, "--help"], stdout: output, stderr: StringIO.new)
      assert_includes output.string, "Usage: ibex #{command}"
    end
  end

  def test_metrics_source_report_matches_public_schema
    with_sources("start: TOKEN", "start: TOKEN") do |before, _after|
      output = StringIO.new

      status = Ibex::CLI.start(["metrics", before], stdout: output, stderr: StringIO.new)
      report = JSON.parse(output.string)

      assert_equal 0, status
      assert_equal "metrics", report.fetch("ibex_report")
      assert_schema("metrics-v1.schema.json", report)
    end
  end

  def test_metrics_text_includes_unresolved_conflicts
    with_sources("start: start start | A", "start: A") do |before, _after|
      output = StringIO.new

      assert_equal 0, Ibex::CLI.start(["metrics", "--format=text", before], stdout: output, stderr: StringIO.new)
      assert_equal "states=4 rules=1 alternatives=2 shift_reduce=1 reduce_reduce=0\n", output.string
    end
  end

  def test_diff_report_has_all_three_classifications_and_matches_schema
    with_sources("start: A\nold: OLD", "start: B\nnew: NEW") do |before, after|
      output = StringIO.new

      status = Ibex::CLI.start(["diff", before, after], stdout: output, stderr: StringIO.new)
      report = JSON.parse(output.string)

      assert_equal 0, status
      %w[symbols rules conflicts warnings].each do |section|
        assert_equal %w[added changed removed], report.fetch(section).keys.sort
      end
      assert_equal(["unreachable_nonterminal:new"], report["warnings"]["added"].map { |entry| entry["id"] })
      assert_schema("diff-v1.schema.json", report)
    end
  end

  def test_diff_text_lists_each_change
    before = "start: e\nspare: A\ne: e '+' e | A |\norder: A | B"
    after = "start: e\nspare: A\nextra: A\ne: e '+' e = A | C\norder: B | A"
    with_sources(before, after) do |old, new|
      output = StringIO.new
      status = Ibex::CLI.start(["diff", "--format=text", old, new], stdout: output, stderr: StringIO.new)

      assert_equal 0, status
      lines = output.string.lines(chomp: true)
      assert_includes lines, "  + C (terminal)"
      rules = lines.drop(lines.index("rules: +1 -0 ~2") + 1).take_while { |line| line.start_with?("  ") }
      assert_equal ["  + extra: A", "  - e: e '+' e", "  - e: A", "  - e: (empty)", "  + e: e '+' e = A", "  + e: C",
                    "  ~ order"], rules
      assert_includes lines, "  + unreachable nonterminal extra"
    end
  end

  def test_diff_text_shows_the_winner_of_a_conflict_and_only_the_metrics_that_change
    with_sources("s: s '+' s | N", "s: s '+' s | N | n\nn: N") do |old, new|
      output = StringIO.new
      Ibex::CLI.start(["diff", "--format=text", old, new], stdout: output, stderr: StringIO.new)
      lines = output.string.lines(chomp: true)

      assert_includes lines, "  + reduce_reduce:$eof:n->N|s->N (definition_order, s->N)"
      assert_equal ["states: 5 -> 6", "productions: 2 -> 4", "reduce_reduce: 0 -> 2"], lines.last(3)
      refute_includes output.string, "shift_reduce: 1"

      output = StringIO.new
      Ibex::CLI.start(["diff", "--format=text", new, old], stdout: output, stderr: StringIO.new)
      assert_equal "reduce_reduce: 2 -> 0", output.string.lines(chomp: true).last
    end
  end

  def test_metrics_accepts_automaton_ir
    Dir.mktmpdir("ibex-metrics") do |directory|
      grammar = normalize("class P\nrule\nstart: TOKEN\nend\n")
      automaton = Ibex::LALR::Builder.new(grammar).build
      path = File.join(directory, "automaton.json")
      File.binwrite(path, Ibex::IR::Serialize.dump(automaton))

      assert_equal 0, Ibex::CLI.start(["metrics", path], stdout: StringIO.new, stderr: StringIO.new)
    end
  end

  private

  def with_sources(before_rules, after_rules)
    Dir.mktmpdir("ibex-analysis") do |directory|
      before = File.join(directory, "before.y")
      after = File.join(directory, "after.y")
      File.binwrite(before, "class Before\nrule\n#{before_rules}\nend\n")
      File.binwrite(after, "class After\nrule\n#{after_rules}\nend\n")
      yield before, after
    end
  end

  def normalize(source)
    ast = Ibex::Frontend::Parser.new(source, file: "analysis.y").parse
    Ibex::Normalizer.new(ast).normalize
  end

  def assert_schema(name, report)
    path = File.expand_path("../schema/#{name}", __dir__)
    errors = JSONSchemer.schema(JSON.parse(File.binread(path))).validate(report).to_a
    assert_empty errors, errors.inspect
  end
end
