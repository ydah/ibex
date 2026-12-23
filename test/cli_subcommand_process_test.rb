# frozen_string_literal: true

require_relative "test_helper"
require "open3"
require "rbconfig"
require "tmpdir"

class CLISubcommandProcessTest < Minitest::Test
  COMMANDS = [
    "--from=automaton-ir -o parser.rb automaton.json",
    "check --ambiguity grammar.y",
    "compare automaton.json automaton.json",
    "debug automaton.json TOKEN",
    "diagnose grammar.y",
    "diff automaton.json automaton.json",
    "doc grammar.y",
    "equiv automaton.json automaton.json",
    "errors --list grammar.y",
    "explain grammar.y",
    "fix conflict.y",
    "fmt grammar.y",
    "fuzz grammar.y",
    "impact automaton.json automaton.json",
    "metrics automaton.json",
    "migrate-check grammar.y",
    "samples --from=automaton-ir automaton.json",
    "validate-ir automaton.json",
    "verify automaton.json"
  ].freeze

  # In-process CLI tests load every feature first, which hides a missing require.
  def test_subcommands_run_in_a_fresh_process
    Dir.mktmpdir("ibex-cli-subcommand") do |directory|
      File.write(File.join(directory, "grammar.y"), "class P\nrule\nstart: start TOKEN | TOKEN\nend\n")
      File.write(File.join(directory, "conflict.y"), "class P\nrule\nstart: start PLUS start | TOKEN\nend\n")
      File.write(File.join(directory, "automaton.json"), run_ibex(directory, "--emit=automaton-ir grammar.y"))

      COMMANDS.each { |command| run_ibex(directory, command) }
    end
  end

  private

  def run_ibex(directory, command)
    stdout, stderr, process = Open3.capture3(
      RbConfig.ruby, "-I#{File.expand_path('../lib', __dir__)}", File.expand_path("../exe/ibex", __dir__),
      *command.split, chdir: directory
    )
    assert_empty stderr, command
    assert_equal 0, process.exitstatus, command
    stdout
  end
end
