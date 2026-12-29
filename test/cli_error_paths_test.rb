# frozen_string_literal: true

require_relative "test_helper"
require "json"
require "stringio"
require "tmpdir"

# An error names a grammar as the command line does, so that an editor or a script can open it.
class CLIErrorPathsTest < Minitest::Test
  UNDEFINED = "class A\nrule\ns: gone\nend\n"
  COMMANDS = [[], %w[verify], %w[explain], %w[samples], %w[doc], %w[diagnose], %w[check --ambiguity]].freeze

  def test_an_error_names_the_grammar_as_the_command_line_does
    in_directory do |directory|
      File.write("a b.y", UNDEFINED)
      COMMANDS.product(["a b.y", "./a b.y", "../#{File.basename(directory)}/a b.y"]).each do |command, path|
        assert_equal [1, "#{path}:3:4: undefined nonterminal gone\n"], invoke(*command, path), [command, path].inspect
      end
    end
  end

  def test_each_of_two_grammars_keeps_its_name
    in_directory do
      File.write("good.y", "class A\nrule\ns: N\nend\n")
      File.write("bad.y", UNDEFINED)
      [%w[good.y ./bad.y], %w[./bad.y good.y]].each do |paths|
        assert_equal [1, "./bad.y:3:4: undefined nonterminal gone\n"], invoke("diff", *paths)
      end
    end
  end

  def test_json_diagnostics_use_the_same_name
    in_directory do
      File.write("g.y", UNDEFINED)
      output = StringIO.new
      Ibex::CLI.start(%w[diagnose --format=json ./g.y], stdout: output, stderr: StringIO.new)

      assert_equal "./g.y", JSON.parse(output.string).dig("diagnostics", 0, "location", "file")
    end
  end

  def test_watch_uses_the_same_name
    in_directory do
      File.write("g.y", UNDEFINED)
      errors = StringIO.new
      status = Ibex::CLI.start(%w[--watch ./g.y], stdout: StringIO.new, stderr: errors, watch_sleeper: ->(_) {},
                                                  watch_iteration_hook: ->(event, *) { 0 if event == :poll })

      assert_equal [0, "./g.y:3:4: undefined nonterminal gone\n"], [status, errors.string]
    end
  end

  def test_an_error_in_another_file_keeps_its_path
    in_directory do |directory|
      File.write("part.y", "fragment\nrule\ns: : N\nend\n")
      File.write("g.y", "class A\npragma extended\ninclude \"part.y\"\nrule\nt: s\nend\n")

      status, text = invoke("./g.y")
      assert_equal [1, "#{File.realpath(directory)}/part.y"], [status, text[/\A[^:]+/]]
    end
  end

  private

  def in_directory
    Dir.mktmpdir("ibex-paths") { |directory| Dir.chdir(directory) { yield directory } }
  end

  def invoke(*arguments)
    output = StringIO.new
    status = Ibex::CLI.start(arguments, stdout: output, stderr: output)
    [status, output.string]
  end
end
