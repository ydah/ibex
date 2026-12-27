# frozen_string_literal: true

require_relative "test_helper"
require "stringio"
require "tmpdir"

class CLIUnreducedProductionsTest < Minitest::Test
  EXPECTED_CONFLICT = "class P\nexpect 1\nrule\ns: x B | A C | A B C\nx: A\nend\n"
  USED_RULES = "class P\nexpect 1\nrule\ns: s s | A\nend\n"

  def test_warnings_name_a_rule_that_conflict_resolution_never_reduces
    status, stderr, report = generate(EXPECTED_CONFLICT, "--warnings=all", "-v")

    assert_equal 0, status
    assert_match(/grammar\.y:5:4: warning: the parser never reduces this rule of x;/, stderr)
    assert_match(/^Productions never reduced: 3$/, report)
  end

  def test_the_warning_is_silent_by_default_and_never_an_error
    assert_equal [0, ""], generate(EXPECTED_CONFLICT).first(2)
    status, stderr, = generate(EXPECTED_CONFLICT, "--warnings=all,error")

    assert_equal 0, status
    assert_match(/grammar\.y:5:4: warning: the parser never reduces/, stderr)
  end

  def test_a_grammar_whose_rules_are_all_reduced_has_no_warning
    status, stderr, report = generate(USED_RULES, "--warnings=all", "-v")

    assert_equal [0, ""], [status, stderr]
    refute_match(/never reduced/, report)
  end

  private

  def generate(source, *options)
    Dir.mktmpdir("ibex-unreduced") do |directory|
      path = File.join(directory, "grammar.y")
      report = "#{path}.output"
      File.write(path, source)
      stderr = StringIO.new
      status = Ibex::CLI.start([*options, "-O", report, "-o", "#{path}.rb", path], stdout: StringIO.new, stderr: stderr)
      [status, stderr.string, File.exist?(report) ? File.read(report) : ""]
    end
  end
end
