# frozen_string_literal: true

require_relative "test_helper"
require "tmpdir"

class CLIErrorsOptionsTest < Minitest::Test
  GRAMMAR = "class P\ntoken A B C UNUSED\nrule\ns: A t C | B t B\nt: A | A t\nend\n"
  UNUSED = /grammar\.y:2:1: warning.*: unused terminal UNUSED/

  def test_each_limit_bounds_the_search
    in_directory do
      complete = errors("--list").first

      assert_equal [complete, ""], errors("--list", "--warnings=none", "--max-tokens=4")
      ["--max-tokens=1", "--max-configurations=1"].each do |limit|
        output, note = errors("--list", "--warnings=none", limit)
        assert_operator output.length, :<, complete.length
        assert_match(/\Anote: no error sentence found within the search limits for states: \d+(?:, \d+)*\n\z/, note)
      end
      %w[--max-tokens --max-configurations].each do |limit|
        assert_equal "(cli):1:1: #{limit} must be positive\n", errors("--list", "#{limit}=0", status: 1).last
      end
    end
  end

  def test_the_warnings_and_the_steps_are_reported_for_each_input
    in_directory do
      { "grammar.y" => [], "grammar.json" => ["--from=grammar-ir"],
        "automaton.json" => ["--from=automaton-ir"] }.each do |path, options|
        assert_match UNUSED, errors("--list", "--warnings=all", *options, input: path).last, path
        assert_empty errors("--list", "--warnings=none", *options, input: path).last
        assert_match UNUSED, errors("--list", "--warnings=all,error", *options, input: path, status: 1).last, path
        assert_match(/reading #{path}$/, errors("--list", "--warnings=none", "-S", *options, input: path).last)
      end
      steps = errors("--update=new.messages", "--warnings=none", "-S").last
      assert_match(/wrote new\.messages$/, steps)
    end
  end

  def test_an_algorithm_builds_the_automaton_of_a_grammar_only
    in_directory do
      lists = %w[lalr lr1].map { |name| errors("--list", "--algorithm=#{name}").first }
      refute_equal(*lists)
      from_ir = errors("--list", "--algorithm=lr1", "--from=grammar-ir", input: "grammar.json").first
      assert_equal lists.last, from_ir

      message = errors("--list", "--algorithm=lr1", "--from=automaton-ir", input: "automaton.json", status: 1).last
      assert_equal "(cli):1:1: --algorithm cannot be combined with --from=automaton-ir\n", message
    end
  end

  def test_an_update_reports_the_changes_and_keeps_the_permissions
    in_directory do
      assert_match(/^uncovered: /, errors("--update").first)
      assert_equal 0o666 & ~File.umask, File.stat("grammar.messages").mode & 0o777
      File.chmod(0o600, "grammar.messages")
      File.write("grammar.y", GRAMMAR.sub(" | B t B", ""))

      assert_match(/^unreachable: /, errors("--update").first)
      assert_equal 0o600, File.stat("grammar.messages").mode & 0o777
    end
  end

  private

  def in_directory
    Dir.mktmpdir("ibex-errors") do |directory|
      Dir.chdir(directory) do
        File.write("grammar.y", GRAMMAR)
        %w[grammar automaton].each do |kind|
          arguments = ["--emit=#{kind}-ir", "--output-file=#{kind}.json", "--warnings=none", "grammar.y"]
          assert_equal 0, Ibex::CLI.start(arguments, stdout: StringIO.new, stderr: StringIO.new)
        end
        yield
      end
    end
  end

  def errors(*options, input: "grammar.y", status: 0)
    output = StringIO.new
    messages = StringIO.new
    assert_equal status, Ibex::CLI.start(["errors", *options, input], stdout: output, stderr: messages), messages.string
    [output.string, messages.string]
  end
end
