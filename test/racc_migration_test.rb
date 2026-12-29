# frozen_string_literal: true

require_relative "test_helper"
require "open3"
require "rbconfig"
require "tmpdir"

class RaccMigrationTest < Minitest::Test
  def test_compatible_grammar_has_an_empty_success_report
    report = Ibex::RaccMigration::Checker.new.check(
      "class Compat\nrule\nstart: TOKEN\nend\n",
      file: "compat.y"
    )

    assert_predicate report, :compatible?
    assert_equal "Compat", report.class_name
    assert_empty report.findings
    assert_includes report.to_text, "compatible"
    assert_predicate report, :frozen?
  end

  def test_runtime_superclass_and_require_are_reported_without_execution
    source = <<~GRAMMAR
      class Legacy < Racc::Parser
      rule
      start: TOKEN
      end
      ---- inner
      require "racc/parser"
    GRAMMAR

    report = Ibex::RaccMigration::Checker.new.check(source, file: "legacy.y")

    refute_predicate report, :compatible?
    assert_equal %w[racc.runtime_superclass racc.runtime_require], report.findings.map(&:code)
    assert_equal %i[error warning], report.findings.map(&:severity)
  end

  def test_yyerror_at_the_end_of_a_rule_is_reported_when_the_grammar_recovers
    check = ->(rule) { Ibex::RaccMigration::Checker.new.check("class Yy\nrule\nitem: #{rule}\nend\n", file: "yy.y") }
    report = check.call("N { yyerror } ';'\n | N N ';' { yyerror }\n | error ';'")

    assert_predicate report, :compatible?
    assert_equal ["racc.yyerror_recovery"], report.findings.map(&:code)
    assert_equal "yy.y:4:14", report.findings.first.location.to_s
    assert_empty check.call("N N ';' { yyerror }").findings
  end

  def test_actions_that_depend_on_the_racc_runtime_are_reported_at_their_position
    source = "class Act\nrule\nstart: item { raise Racc::ParseError }\n" \
             "item: A { yyaccept } B { require 'racc/parser.rb' }\nend\n"
    report = Ibex::RaccMigration::Checker.new.check(source, file: "act.y")

    assert_predicate report, :compatible?
    found = report.findings.map { |finding| [finding.code, finding.location.to_s] }
    assert_equal [["racc.runtime_constant", "act.y:3:21"], ["racc.yyaccept_result", "act.y:4:11"],
                  ["racc.runtime_require", "act.y:4:26"]], found
  end

  def test_default_mode_syntax_and_normalization_errors_are_structured
    syntax = Ibex::RaccMigration::Checker.new.check(
      "class Extended\nrule\nstart: TOKEN?\nend\n",
      file: "extended.y"
    )
    normalization = Ibex::RaccMigration::Checker.new.check(
      "class Options\noptions mystery\nrule\nstart: TOKEN\nend\n",
      file: "options.y"
    )

    assert_equal ["racc.syntax"], syntax.findings.map(&:code).uniq
    assert_equal ["racc.normalization"], normalization.findings.map(&:code)
    refute_predicate syntax, :compatible?
    refute_predicate normalization, :compatible?
  end

  def test_a_normalization_error_keeps_its_position_when_a_name_looks_like_one
    source = "class Named\ntoken T\nrule\nstart: T = 'q:3:4: z'\nend\n"
    finding = Ibex::RaccMigration::Checker.new.check(source, file: "named.y").findings.fetch(0)

    assert_equal ["named.y:4:8", "undefined precedence symbol 'q:3:4: z'"], [finding.location.to_s, finding.message]
  end

  def test_a_finding_in_code_of_several_lines_names_the_place_of_the_word
    source = "class P\nrule\ns: A {\n  a = 1\n  é; Racc::X }\nend\n---- header\n\n require 'racc/parser'\n" \
             "---- inner\ndef x\n  Racc::Y\n  Racc::Z\nend\n"
    findings = Ibex::RaccMigration::Checker.new.check(source, file: "g.y").findings

    assert_equal(%w[g.y:5:6 g.y:9:2 g.y:12:3], findings.map { |finding| finding.location.to_s })
  end

  def test_findings_are_in_source_order_and_then_errors_first
    source = "class P < Racc::Parser\nrule\ns: A { Racc::X; yyaccept }\n  | error { yyerror }\nend\n" \
             "---- header\nrequire 'racc/parser'\nRacc::Y\n"
    findings = Ibex::RaccMigration::Checker.new.check(source, file: "g.y").findings
    actual = findings.map { |finding| [finding.location.line, finding.severity.to_s, finding.code] }

    assert_equal [
      [1, "error", "racc.runtime_superclass"], [3, "warning", "racc.runtime_constant"],
      [3, "warning", "racc.yyaccept_result"], [4, "warning", "racc.yyerror_recovery"],
      [7, "warning", "racc.runtime_require"], [8, "warning", "racc.runtime_constant"]
    ], actual
  end

  def test_a_normalization_error_keeps_a_position_with_two_digits
    source = "class P\nrule\n#{"\n" * 9}s:          A = NONE\nend\n"
    finding = Ibex::RaccMigration::Checker.new.check(source, file: "g.y").findings.first

    assert_equal ["racc.normalization", 12, 13], [finding.code, finding.location.line, finding.location.column]
  end

  def test_generated_harness_is_valid_and_runs_both_parsers_in_children
    Dir.mktmpdir("ibex-migration-test-") do |directory|
      grammar = File.join(directory, "grammar.y")
      harness = File.join(directory, "harness.rb")
      generator = File.join(directory, "fake-generator")
      File.write(grammar, "class CompatHarness\nrule\nstart: TOKEN\nend\n")
      File.write(generator, fake_generator_source)
      File.chmod(0o755, generator)

      source = Ibex::RaccMigration::Harness.generate("CompatHarness")
      source = source.sub(
        /CASES = \[\n.*?\n\]\.freeze/m,
        'CASES = [{ name: "value", tokens: [[:TOKEN, 7]] }].freeze'
      )
      File.write(harness, source)

      syntax_output, syntax_error, syntax_status = Open3.capture3(RbConfig.ruby, "-c", harness)
      assert syntax_status.success?, "#{syntax_output}#{syntax_error}"
      output, error, status = Open3.capture3(
        { "RACC" => generator, "IBEX" => generator },
        RbConfig.ruby,
        harness,
        grammar
      )
      assert status.success?, error
      assert_equal "ok value\n", output
    end
  end

  def test_harness_requires_reviewed_cases_before_running_tools
    Dir.mktmpdir("ibex-migration-empty-") do |directory|
      grammar = File.join(directory, "grammar.y")
      harness = File.join(directory, "harness.rb")
      File.write(grammar, "class EmptyHarness\nrule\nstart: TOKEN\nend\n")
      File.write(harness, Ibex::RaccMigration::Harness.generate("EmptyHarness"))

      _output, error, status = Open3.capture3(
        { "RACC" => File.join(directory, "missing"), "IBEX" => File.join(directory, "missing") },
        RbConfig.ruby,
        harness,
        grammar
      )
      refute status.success?
      assert_includes error, "add at least one reviewed entry to CASES"
    end
  end

  private

  def fake_generator_source
    <<~RUBY
      #!/usr/bin/env ruby
      output = ARGV.fetch(ARGV.index("-o") + 1)
      File.write(output, <<~'PARSER')
        class CompatHarness
          def do_parse
            token = next_token
            token && token.fetch(1)
          end
        end
      PARSER
    RUBY
  end
end
