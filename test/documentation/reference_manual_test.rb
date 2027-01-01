# frozen_string_literal: true

require_relative "../test_helper"
require "open3"
require "rbconfig"
require "tmpdir"

class ReferenceManualTest < Minitest::Test
  ROOT = File.expand_path("../..", __dir__)
  MANUAL = File.read(File.join(ROOT, "site/reference/manual.md"))

  def test_every_complete_grammar_generates_a_parser
    grammars = MANUAL.scan(/^```text\n(class .*?)^```$/m).flatten
    refute_empty grammars

    grammars.each do |source|
      grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "manual.y").parse).normalize
      automaton = Ibex::LALR::Builder.new(grammar).build
      Module.new.module_eval(Ibex::Codegen::Ruby.new(automaton).generate)
    end
  end

  def test_the_documented_output_of_commands_is_current
    Dir.mktmpdir("ibex-manual") do |directory|
      {
        %w[test --coverage=100 lists.y] => ["Lists", "ok 1 - accept"],
        %w[explain if.y] => ["Statements", "Conflict 1: state 6"],
        %w[-C --warnings=error options.y] => ["Options", "options.y:4:15: "]
      }.each do |arguments, (class_name, start)|
        File.write(File.join(directory, arguments.last), MANUAL[/^```text\n(class #{class_name}\n.*?)^```$/m, 1])
        command = [RbConfig.ruby, "-W0", "-I#{ROOT}/lib", "#{ROOT}/exe/ibex", *arguments]
        output, = Open3.capture2e(*command, chdir: directory)

        assert_includes output, MANUAL[/^```text\n(#{Regexp.escape(start)}.*?)^```$/m, 1].chomp, arguments.join(" ")
      end
    end
  end

  def test_every_generator_option_is_described
    help, status = Open3.capture2(RbConfig.ruby, "-Ilib", "exe/ibex", "--help", chdir: ROOT)
    assert status.success?

    options = help[/.*?(?=^Subcommands:)/m].scan(/(?<=[ ,])--?[a-zA-Z][a-z-]*/).uniq
    assert_empty(options.reject { |option| MANUAL.match?(/`#{option}\b/) })
  end
end
