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

  def test_syntax_errors_are_reported_in_a_fresh_process
    Dir.mktmpdir("ibex-cli-syntax") do |directory|
      {
        "class P\ntokens A\nrule\ns: A\nend\n" =>
          "2:1: expected a declaration or rule, got tokens; did you mean `token`?",
        "class P\n%token A\nrule\ns: A\nend\n" => "2:1: unexpected character \"%\"; write `token NAME`",
        "class P\nconvert\nA 'x'\nrule\ns: A\nend\n" =>
          "4:1: expected a quoted Ruby conversion expression; write `end` after the last conversion"
      }.each do |source, message|
        File.write(File.join(directory, "grammar.y"), source)
        _stdout, stderr, process = capture_ibex(directory, "grammar.y")

        assert_equal "#{File.realpath(directory)}/grammar.y:#{message}\n", stderr
        assert_equal 1, process.exitstatus
      end
    end
  end

  private

  def run_ibex(directory, command)
    stdout, stderr, process = capture_ibex(directory, command)
    assert_empty stderr, command
    assert_equal 0, process.exitstatus, command
    stdout
  end

  def capture_ibex(directory, command)
    Open3.capture3(
      RbConfig.ruby, "-I#{File.expand_path('../lib', __dir__)}", File.expand_path("../exe/ibex", __dir__),
      *command.split, chdir: directory
    )
  end
end
