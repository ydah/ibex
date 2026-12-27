# frozen_string_literal: true

require_relative "test_helper"
require "json_schemer"
require "stringio"
require "tmpdir"

class CLIDebugTest < Minitest::Test
  AUTOMATON = File.expand_path("fixtures/ir/automaton.json", __dir__)
  GRAMMAR = File.expand_path("fixtures/ir/grammar.json", __dir__)
  SCHEMA = JSONSchemer.schema(
    JSON.parse(File.read(File.expand_path("../schema/table-simulation-v1.schema.json", __dir__)))
  )

  def test_json_simulation_is_schema_valid_and_deterministic
    arguments = ["debug", AUTOMATON, "NUMBER", "PLUS", "NUMBER", "--format=json"]
    first = StringIO.new
    second = StringIO.new

    assert_equal 0, run_cli(arguments, stdout: first)
    assert_equal 0, run_cli(arguments, stdout: second)
    assert_equal first.string, second.string
    document = JSON.parse(first.string)
    assert_empty SCHEMA.validate(document).to_a
    assert_equal "accepted", document.fetch("status")
    assert_equal %w[NUMBER PLUS NUMBER], document.fetch("tokens")
  end

  def test_text_simulation_reports_an_implicit_error_with_nonzero_status
    output = StringIO.new
    assert_equal 1, run_cli(["debug", AUTOMATON, "PLUS"], stdout: output)

    assert_includes output.string, "state=0 token=\"PLUS\" action=error source=implicit"
    assert output.string.end_with?("status=error\n")
  end

  def test_stdin_mode_processes_tokens_once_and_finishes_on_blank_line
    input = StringIO.new("NUMBER\nPLUS\nNUMBER\n\n")
    output = StringIO.new

    assert_equal 0, run_cli(["debug", AUTOMATON], stdin: input, stdout: output)
    action_lines = output.string.lines.count { |line| line.match?(/\A\d+:/) }
    status_lines = output.string.lines.count { |line| line == "status=accepted\n" }
    assert_equal 7, action_lines
    assert_equal 1, status_lines
  end

  def test_grammar_source_and_grammar_ir_give_the_same_steps_as_automaton_ir
    Dir.mktmpdir do |directory|
      source = File.join(directory, "list.y")
      File.write(source, "class List\nrule\nlist: list ITEM { raise 'must not run' } | ITEM\nend\n")
      inputs = [source] + %w[grammar automaton].map do |kind|
        path = File.join(directory, "#{kind}.json")
        assert_equal 0, run_cli(["--emit=#{kind}-ir", "-o", path, source])
        path
      end
      outputs = inputs.map do |path|
        output = StringIO.new
        assert_equal 0, run_cli(["debug", path, "ITEM", "ITEM"], stdout: output)
        output.string
      end

      assert_equal 1, outputs.uniq.length
      assert_includes outputs.first, "status=accepted"
    end
  end

  def test_reductions_before_a_syntax_error_match_the_generated_parser
    Dir.mktmpdir do |directory|
      source = File.join(directory, "eager.y")
      rules = "s: A B { @seen << 0 } | list C D\nlist: item { @seen << 2 }\nitem: E { @seen << 3 }\nother: F G H I J"
      File.write(source, <<~GRAMMAR)
        class DebugEagerParser
        rule
        #{rules}
        end
        ---- inner
        def run(tokens)
          @seen = []
          @tokens = tokens.map { |token| [token.to_sym, token] }
          do_parse
        rescue Ibex::Runtime::ParseError
          @seen
        end
        def next_token = @tokens.shift
      GRAMMAR
      parser = File.join(directory, "eager.rb")
      assert_equal 0, run_cli(["-o", parser, source])
      load parser

      [%w[A B F], %w[E F], %w[E C F]].each do |tokens|
        output = StringIO.new
        assert_equal 1, run_cli(["debug", source, *tokens, "--format=json"], stdout: output)
        reductions = JSON.parse(output.string).fetch("steps").filter_map { |step| step.fetch("production_id") }

        assert_equal DebugEagerParser.new.run(tokens), reductions, tokens.inspect
      end
    end
  end

  def test_rejects_other_ir_unknown_tokens_and_invalid_budgets
    cases = [
      ["debug"],
      ["debug", GRAMMAR, "MISSING"],
      ["debug", AUTOMATON, "MISSING"],
      ["debug", AUTOMATON, "NUMBER", "--max-steps=1"],
      ["debug", AUTOMATON, "NUMBER", "--max-stack=0"]
    ]

    cases.each do |arguments|
      errors = StringIO.new
      assert_equal 1, run_cli(arguments, stderr: errors), arguments.inspect
      refute_empty errors.string
    end
  end

  def test_simulation_can_begin_at_another_start_symbol
    Dir.mktmpdir("ibex-debug") do |directory|
      path = File.join(directory, "grammar.y")
      File.write(path, "class P\npragma extended\nstart first second\nrule\nfirst: A\nsecond: B\nend\n")
      errors = StringIO.new

      assert_equal 1, run_cli(["debug", path, "B"])
      assert_equal 0, run_cli(["debug", "--start=second", path, "B"])
      assert_equal 1, run_cli(["debug", "--start=third", path, "B"], stderr: errors)
      assert_includes errors.string, "unknown start symbol third"
    end
  end

  private

  def run_cli(arguments, stdin: StringIO.new, stdout: StringIO.new, stderr: StringIO.new)
    Ibex::CLI.start(arguments, stdin: stdin, stdout: stdout, stderr: stderr)
  end
end
