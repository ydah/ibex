# frozen_string_literal: true

require_relative "test_helper"
require "json"
require "stringio"
require "tmpdir"

module CLIGenerationHelper
  GRAMMAR = <<~GRAMMAR
    class P
    rule
      start: A | start A { result = val[0].to_i + 1 }
    end
    ---- inner
    def helper = 1
    ---- footer
    FOOTER = 1
  GRAMMAR
  # LALR merges the two states that follow C, so it cannot tell x from y. Canonical LR(1) can.
  INADEQUATE = <<~GRAMMAR
    class P
    rule
      s: A x D | B y D | A y E | B x E
      x: C
      y: C
    end
  GRAMMAR

  def in_directory(files, &block)
    Dir.mktmpdir do |directory|
      files.each { |name, content| File.write(File.join(directory, name), content) }
      Dir.chdir(directory, &block)
    end
  end

  def run_cli(*arguments)
    output = StringIO.new
    errors = StringIO.new
    [Ibex::CLI.start(arguments, stdout: output, stderr: errors), output.string, errors.string]
  end

  def emit(format, *arguments)
    assert_equal 0, run_cli(*arguments, "--emit=#{format}", "-o", "emitted").first
    File.read("emitted")
  end

  def assert_rejected(message, *arguments)
    status, output, errors = run_cli(*arguments)
    assert_equal [1, ""], [status, output], arguments.inspect
    assert_includes errors, message, arguments.inspect
  end

  def automaton_of(source)
    in_directory("g.y" => source) do
      Ibex::LALR::Builder.new(Ibex::Normalizer.new(Ibex::Frontend::Resolver.new("g.y").resolve).normalize).build
    end
  end
end

# Runs the generate command in this process.
class CLIGenerationOptionsTest < Minitest::Test
  include CLIGenerationHelper

  CODE_OPTIONS = {
    [] => {},
    ["-E"] => { embedded: true }, ["--embedded"] => { embedded: true },
    ["-t"] => { debug: true }, ["--debug"] => { debug: true }, ["-g"] => { debug: true },
    ["-l"] => { line_convert: false }, ["--no-line-convert"] => { line_convert: false },
    ["--line-convert-all"] => { line_convert_all: true },
    ["--line-convert-all", "-l"] => { line_convert: false },
    ["-a"] => { omit_action_call: false }, ["--no-omit-actions"] => { omit_action_call: false },
    ["--superclass=Base"] => { superclass: "Base" },
    ["-e"] => { executable: "/usr/bin/env ruby" }, ["--executable=jruby"] => { executable: "jruby" },
    ["--table=plain"] => { table: :plain },
    ["-F"] => {}, ["--frozen"] => {}, ["-P"] => {}, ["-D", "x"] => {}
  }.freeze

  def test_options_that_change_the_generated_code
    in_directory("g.y" => GRAMMAR) do
      automaton = automaton_of(GRAMMAR)
      sources = CODE_OPTIONS.to_h do |arguments, library_options|
        assert_equal [0, "", ""], run_cli("g.y", *arguments), arguments.inspect
        expected = Ibex::Codegen::Ruby.new(automaton, **library_options).generate
        assert_equal expected, File.read("g.rb"), arguments.inspect
        assert_equal library_options.key?(:executable), File.executable?("g.rb"), arguments.inspect
        [arguments, File.read("g.rb").tap { File.delete("g.rb") }]
      end
      assert_equal CODE_OPTIONS.values.uniq.length, sources.values.uniq.length, "each option changes the code"
    end
  end

  def test_executable_mode
    in_directory("g.y" => GRAMMAR) do
      run_cli("g.y", "-o", "p.rb", "-e")

      assert_equal 0o755 & ~File.umask, File.stat("p.rb").mode & 0o777
    end
  end

  def test_side_outputs
    automaton = automaton_of(GRAMMAR)
    expected = {
      "dot" => Ibex::Codegen::Dot.render(automaton), "mermaid" => Ibex::Codegen::Mermaid.render(automaton),
      "html" => Ibex::Codegen::HTML.render(automaton), "railroad" => Ibex::Codegen::Railroad.render(automaton.grammar),
      "rbs" => Ibex::Codegen::RBS.new(automaton).generate,
      "action-source" => Ibex::Codegen::ActionSource.new(automaton).generate
    }
    in_directory("g.y" => GRAMMAR) do
      assert_equal [0, "", ""], run_cli("g.y", *expected.keys.map { |name| "--#{name}=#{name}.out" })
      expected.each { |name, content| assert_equal content, File.read("#{name}.out"), name }
      assert_equal [0, "", ""], run_cli("g.y", "--rbs", "--action-source", "--manifest")
      assert_equal expected["rbs"], File.read("g.rbs")
      assert_equal expected["action-source"], File.read("g.actions.rb")
      assert_path_exists "g.ibex.json"
    end
  end

  def test_empty_output_paths_are_rejected_before_anything_is_written
    in_directory("g.y" => GRAMMAR) do
      %w[output-file=:parser rbs=:rbs dot=:dot mermaid=:mermaid html=:html railroad=:railroad
         log-file=:report].each do |entry|
        option, label = entry.split(":")
        status, output, errors = run_cli("g.y", "--#{option}")

        assert_equal [1, ""], [status, output], option
        assert_equal "(cli):1:1: #{label} path must not be empty\n", errors.delete_prefix("ibex: ")
        assert_equal ["g.y"], Dir.children(".")
      end
    end
  end

  def test_check_reports_missing_and_stale_files_and_writes_nothing
    in_directory("g.y" => GRAMMAR) do
      assert_match(/g\.rb:1:1: generated parser is missing/, run_cli("--check", "g.y").last)
      run_cli("g.y", "--rbs", "--action-source")
      check = ["--check", "g.y", "--rbs", "--action-source", "-S"]
      status, _output, errors = run_cli(*check)
      assert_equal 0, status
      assert_includes errors, "reading g.y"
      assert_includes errors, "building lalr automaton"
      { "g.rb" => "parser", "g.rbs" => "RBS signature", "g.actions.rb" => "action source" }.each do |path, label|
        content = File.read(path)
        File.write(path, "#{content}\n")
        status, _output, errors = run_cli(*check)
        assert_equal 1, status
        assert_includes errors, "#{path}:1:1: generated #{label} is stale; regenerate it with the same options"
        assert_equal "#{content}\n", File.read(path)
        File.write(path, content)
      end
      run_cli(*check, "-v", "--dot=g.dot", "--railroad=g.svg")
      assert_equal %w[g.actions.rb g.rb g.rbs g.y], Dir.children(".").sort
    end
  end

  def test_conflicting_and_missing_arguments
    in_directory("g.y" => GRAMMAR, "h.y" => GRAMMAR) do
      {
        [] => "grammar file is required", %w[g.y h.y] => "only one grammar file may be specified",
        %w[g.y --manifest --emit=sets] => "--manifest requires --emit=ruby",
        %w[g.y --manifest -C] => "--manifest and --check-only cannot be combined",
        %w[g.y --action-source --emit=sets] => "--action-source requires --emit=ruby",
        %w[g.y --action-source -C] => "--action-source and --check-only cannot be combined",
        %w[g.y --action-source=] => "action source output path is required",
        %w[g.y --check --emit=sets] => "--check requires --emit=ruby",
        %w[g.y --check -C] => "--check and --check-only cannot be combined",
        %w[g.y -o g.y] => "paths must be distinct: parser=g.y, input=g.y",
        %w[g.y -o ./x/../g.y] => "paths must be distinct",
        %w[g.y -o G.Y] => "paths must be distinct",
        %w[g.y --lang] => "missing argument: --lang", %w[g.y --lang=] => "missing argument: --lang"
      }.each { |arguments, message| assert_rejected(message, *arguments) }
      assert_equal %w[g.y h.y], Dir.children(".").sort
    end
  end

  def test_information_options
    assert_equal [0, "ibex #{Ibex::VERSION}\n", ""], run_cli("--version")
    [*Ibex::CLI::COMMANDS.keys, "import bison", "coverage collect"].each do |command|
      assert_equal [0, "ibex #{Ibex::VERSION}\n", ""], run_cli(*command.split, "--version"), command
    end
    assert_equal [0, "ibex #{Ibex::VERSION}\n", ""], run_cli("--runtime-version")
    status, output, errors = run_cli("--copyright")
    assert_equal [0, ""], [status, errors]
    assert_match(/\AIbex #{Regexp.escape(Ibex::VERSION)} Copyright \(c\) \d{4} \S.*\n\z/, output)
  end

  def test_language_option_applies_wherever_it_is_written
    in_directory({}) do
      english = run_cli("missing.y").last
      japanese = run_cli("--lang", "ja", "missing.y").last

      refute_equal english, japanese
      assert_equal japanese, run_cli("missing.y", "--lang", "ja").last
      assert_equal japanese, run_cli("--lang=ja", "missing.y").last
      assert_equal english, run_cli("--lang", "ja", "--lang", "en", "missing.y").last
      assert_equal english, run_cli("--lang=fr", "missing.y").last
    end
  end

  def test_help_names_every_command
    status, output, errors = run_cli("--help")
    assert_equal [0, ""], [status, errors]
    assert output.start_with?("Usage: ibex [options] grammarfile\n")
    commands = Ibex::CLI::COMMANDS.keys
    listed = output.lines.drop_while { |line| line != "Subcommands:\n" }.drop(1).map { |line| line.split.first }
    assert_empty commands - listed
    [["help"], ["-h"]].each { |arguments| assert_equal [0, output, ""], run_cli(*arguments), arguments.inspect }
    # The help of `debug` comes from OptionParser, which ends the process.
    (commands - ["debug"]).each do |command|
      help = run_cli(command, "--help")
      assert_equal [0, ""], help.values_at(0, 2), command
      assert_equal [help, help], [run_cli("help", command), run_cli(command, "-h")], command
    end
  end

  def test_a_grammar_named_help_is_still_a_grammar
    in_directory("help" => "class P\nrule\ns: A\nend\n") do
      assert_equal [0, "", ""], run_cli("help", "-o", "parser.rb")
      assert_path_exists "parser.rb"
    end
  end
end

# Runs the generate command with grammars that LALR cannot parse and with documents in place of grammars.
class CLIGenerationDocumentsTest < Minitest::Test
  include CLIGenerationHelper

  def test_ielr_report_lists_the_actions_that_lalr_merging_changes
    in_directory("g.y" => INADEQUATE) do
      status, output, errors = run_cli("--ielr-report", "g.y")
      report = JSON.parse(output)
      assert_equal 0, status
      assert_equal "g.y:1:1: 2 reduce/reduce conflicts", errors.lines.first.chomp
      assert_equal %w[lalr1 lr1], report.values_at("algorithm", "canonical_algorithm")
      refute report.fetch("truncated")
      grammar = automaton_of(INADEQUATE).grammar
      # After "A C" and "B C" the merged state always reduces to x, which is wrong before E and D respectively.
      differences = report.fetch("differences").map do |difference|
        [difference.fetch("kind"), *difference.values_at("canonical", "target").map do |action|
          [action.fetch("type"), grammar.symbol_by_id(grammar.productions[action.fetch("production")].lhs).name]
        end]
      end
      assert_equal [["action", %w[reduce y], %w[reduce x]]] * 2, differences
      %w[ielr lr1].each do |algorithm|
        status, output, errors = run_cli("--ielr-report", "--algorithm=#{algorithm}", "g.y")
        assert_equal [0, "", []], [status, errors, JSON.parse(output).fetch("differences")]
      end
    end
  end

  def test_intermediate_documents_resume_with_every_emit_format
    in_directory("g.y" => INADEQUATE) do
      run_cli("g.y", "--emit=automaton-ir", "-o", "a.json")
      run_cli("g.y", "--emit=grammar-ir", "-o", "g.json")
      formats = %w[ruby sets grammar-ir automaton-ir]
      direct = formats.to_h { |format| [format, emit(format, "g.y")] }
      formats.each do |format|
        assert_equal direct[format], emit(format, "--from=automaton-ir", "a.json"), format
        assert_equal direct[format], emit(format, "--from=grammar-ir", "g.json"), format
      end
      conflicts = "a.json:1:1: 2 reduce/reduce conflicts\n"
      assert_equal conflicts, run_cli("--from=automaton-ir", "--emit=automaton-ir", "a.json").last
      assert_equal conflicts, run_cli("--from=automaton-ir", "a.json", "-o", "p.rb", "-v", "--dot=p.dot").last
      assert_equal Ibex::Codegen::Dot.render(automaton_of(INADEQUATE)), File.read("p.dot")
      assert_path_exists "a.output"
      assert_equal [0, "", ""], run_cli("--from=automaton-ir", "-C", "a.json")
    end
  end

  def test_intermediate_document_errors
    in_directory("g.y" => GRAMMAR) do
      run_cli("g.y", "--emit=automaton-ir", "-o", "a.json")
      run_cli("g.y", "--emit=grammar-ir", "-o", "g.json")
      {
        %w[--from=grammar-ir a.json] => "a.json:1:1: expected grammar-ir input",
        %w[--from=automaton-ir g.json] => "g.json:1:1: expected automaton-ir input",
        %w[--from=automaton-ir --emit=ast a.json] => "AST cannot be reconstructed from Automaton IR",
        %w[--from=automaton-ir --emit=lexer-ir a.json] => "grammar does not declare a lexer",
        %w[--from=automaton-ir --algorithm=lr1 a.json] => "--algorithm cannot be combined with --from=automaton-ir",
        %w[--from=automaton-ir --entry-isolation a.json] =>
          "--entry-isolation cannot be combined with --from=automaton-ir",
        %w[--from=automaton-ir a.json -o a.json] => "paths must be distinct"
      }.each { |arguments, message| assert_rejected(message, *arguments) }
    end
  end
end
