# frozen_string_literal: true

require_relative "test_helper"
require "stringio"
require "tmpdir"

class CLIIRToolsTest < Minitest::Test
  def test_validate_ir_reports_the_current_document_kind
    output = StringIO.new
    assert_equal 0, run_cli(["validate-ir", fixture_path("grammar.json")], stdout: output)
    assert_equal "valid current grammar IR\n", output.string
  end

  def test_validate_ir_names_each_kind_of_document
    lexer = "class P\npragma extended\ntoken A\nlexer\nA /a/\nend\nrule\ns: A\nend\n"
    grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(lexer, file: "g.y").parse).normalize
    automaton = Ibex::LALR::Builder.new(grammar).build
    Dir.mktmpdir do |directory|
      { "grammar" => grammar, "lexer" => grammar.lexer, "automaton" => automaton }.each do |kind, value|
        path = File.join(directory, "#{kind}.json")
        File.write(path, Ibex::IR::Serialize.dump(value))
        output = StringIO.new

        assert_equal 0, run_cli(["validate-ir", path], stdout: output)
        assert_equal "valid current #{kind} IR\n", output.string
      end
    end
  end

  def test_validate_ir_takes_one_file
    output = StringIO.new
    assert_equal 0, run_cli(["validate-ir", "--help"], stdout: output)
    assert_equal "Usage: ibex validate-ir FILE\n", output.string

    [[], %w[a b], %w[--help a]].each do |files|
      errors = StringIO.new
      assert_equal 1, run_cli(["validate-ir", *files], stderr: errors)
      assert_equal "(cli):1:1: validate-ir requires exactly one IR file\n", errors.string
    end
  end

  def test_validate_ir_normalizes_invalid_input_to_a_positioned_error
    Dir.mktmpdir do |directory|
      path = File.join(directory, "broken.json")
      File.write(path, '{"ibex_ir":"grammar","schema_version":1}')
      errors = StringIO.new

      assert_equal 1, run_cli(["validate-ir", path], stderr: errors)
      assert_match(/\A#{Regexp.escape(path)}:1:1: \$ is missing required field "class_name"\n\z/, errors.string)
    end
  end

  def test_commands_that_read_ir_name_a_file_that_is_not_ir
    Dir.mktmpdir do |directory|
      path = File.join(directory, "grammar.y")
      File.write(path, "class P\nrule\ns: A\nend\n")
      valid = fixture_path("grammar.json")
      [["validate-ir", path], ["compare", valid, path], ["--from=grammar-ir", path], ["--from=automaton-ir", path],
       ["samples", "--from=grammar-ir", path], ["errors", "--list", "--from=grammar-ir", path]].each do |arguments|
        errors = StringIO.new

        assert_equal 1, run_cli(arguments, stderr: errors), arguments.inspect
        assert_match(/\A#{Regexp.escape(path)}:1:1: expected an IR document; /, errors.string, arguments.inspect)
      end
    end
  end

  def test_compare_reports_deterministic_structural_changes
    output = StringIO.new
    assert_equal 0, run_cli(
      ["compare", fixture_path("grammar.json"), fixture_path("grammar.json")], stdout: output
    )
    result = JSON.parse(output.string)
    assert_equal "grammar", result.fetch("kind")
    assert_empty result.dig("symbols", "added")
    assert_equal 0, result.dig("productions", "count", "delta")
  end

  private

  def run_cli(arguments, stdout: StringIO.new, stderr: StringIO.new)
    Ibex::CLI.start(arguments, stdout: stdout, stderr: stderr)
  end

  def fixture_path(name)
    File.expand_path("fixtures/ir/#{name}", __dir__)
  end
end
