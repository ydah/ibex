# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../support/racc_command"
require "fileutils"
require "open3"
require "rbconfig"
require "stringio"
require "tmpdir"

# Runs generated migration harnesses with racc and with this checkout of Ibex.
class MigrationHarnessCompatibilityTest < Minitest::Test
  GRAMMAR = <<~RUBY
    class Comparison
    prechigh
      left '+'
      nonassoc '<'
    preclow
    convert
      NUM ':number'
      '+' 'PLUS'
    end
    rule
    expr: expr '<' expr { result = Node.new(val) }
        | expr '+' expr { result = Node.new(val) }
        | NUM { raise ParseError, "too large" if val[0] == 100; result = val[0] }
    end
    ---- header
    PLUS = Object.new
    ---- inner
    Node = Class.new { def initialize(children) = @children = children }
  RUBY

  def setup
    skip "racc command is not installed" unless RaccCommand.installed?
  end

  def test_sampled_and_rejected_inputs_agree
    rejected = [
      '{ name: "syntax", tokens: [[:number, 1], [{ code: "PLUS" }, "+"]] }',
      '{ name: "action", tokens: [[:number, 100]] }'
    ]
    output, error, status = run_harness { |source| add_cases(source, rejected) }

    assert status.success?, error
    assert_equal ["ok action", "ok sample 1", "ok sample 2", "ok sample 3", "ok syntax"], output.lines(chomp: true).sort
  end

  def test_a_changed_result_is_a_difference
    output, error, status = run_harness(ibex_grammar: GRAMMAR.sub("left '+'", "right '+'")) do |source|
      plus = '[{ code: "PLUS" }, "+"]'
      add_cases(source, ["{ name: 'chain', tokens: [[:number, 1], #{plus}, [:number, 2], #{plus}, [:number, 3]] }"])
    end

    refute status.success?, output
    assert_includes error, "difference chain"
  end

  def test_the_harness_names_its_missing_argument
    _output, error, status = run_harness(arguments: [], &:itself)

    assert_equal 1, status.exitstatus
    assert_match(/\Ausage: ruby .*harness\.rb GRAMMAR\n\z/, error)
  end

  private

  def add_cases(source, cases)
    source.sub("CASES = [") { "CASES = [\n  #{cases.join(",\n  ")}," }
  end

  def run_harness(ibex_grammar: GRAMMAR, arguments: nil)
    Dir.mktmpdir("ibex-migration-harness-test-") do |directory|
      grammar = File.join(directory, "grammar.y")
      other = File.join(directory, "other.y")
      harness = File.join(directory, "harness.rb")
      File.write(grammar, GRAMMAR)
      File.write(other, ibex_grammar)
      assert_equal 0, Ibex::CLI.start(["migrate-harness", "--samples=3", "-o", harness, grammar],
                                      stdout: StringIO.new, stderr: StringIO.new)
      File.write(harness, yield(File.read(harness)))
      Open3.capture3({ "IBEX" => ibex_command(directory, other) }, RbConfig.ruby, harness, *(arguments || [grammar]))
    end
  end

  # Generates from `grammar`, whichever grammar the harness names.
  def ibex_command(directory, grammar)
    root = File.expand_path("../..", __dir__)
    command = File.join(directory, "ibex")
    File.write(command, <<~SH)
      #!/bin/sh
      exec "#{RbConfig.ruby}" -I"#{root}/lib" "#{root}/exe/ibex" "$1" "$2" "$3" "#{grammar}"
    SH
    FileUtils.chmod(0o755, command)
    command
  end
end
