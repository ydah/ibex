# frozen_string_literal: true

require_relative "test_helper"
require "json"
require "stringio"
require "tmpdir"

class CLIIncludesTest < Minitest::Test
  def test_output_does_not_depend_on_where_the_grammar_is
    outputs = Array.new(2) do
      with_include_grammar do |root, _fragment, directory|
        parser = File.join(directory, "parser.rb")

        assert_equal 0, invoke(["--mode=extended", "--manifest", "-o", parser, root]).fetch(:status)
        refute_includes File.read(parser), directory
        File.read(parser)
      end
    end

    assert_equal outputs.first, outputs.last
  end

  def test_generation_errors_name_the_file_that_the_user_can_open
    Dir.mktmpdir("ibex-cli-error") do |directory|
      Dir.mkdir(File.join(directory, "sub"))
      File.write(File.join(directory, "sub/root.y"), "class P\nrule\ns: A { result = @9 }\nend\n")
      result = Dir.chdir(directory) { invoke(["-o", "parser.rb", "sub/root.y"]) }

      assert_equal 1, result.fetch(:status)
      assert_includes result.fetch(:stderr), "sub/root.y:3:6: semantic location @9"
    end
  end

  def test_warnings_name_the_file_that_the_user_can_open
    Dir.mktmpdir("ibex-cli-warning") do |directory|
      Dir.mkdir(File.join(directory, "sub"))
      File.write(File.join(directory, "sub/root.y"), "class P\npragma extended\ninclude \"part.y\"\nrule\ns: x\nend\n")
      File.write(File.join(directory, "sub/part.y"), "fragment\nrule\nx:\n  | A\nend\n")
      warnings = Dir.chdir(directory) { invoke(["-C", "--warnings=all", "sub/root.y"]) }.fetch(:stderr)

      assert_match(%r{^sub/part\.y:4:\d+: }, warnings)
    end
  end

  def test_pipeline_diagnostics_and_mode_gate_resolve_fragments
    with_include_grammar do |root, fragment, directory|
      output = StringIO.new
      result = invoke(["--mode=extended", "--emit=grammar-ir", root], stdout: output)
      document = JSON.parse(output.string)

      assert_equal 0, result.fetch(:status)
      assert_equal ".", document.fetch("source_provenance").fetch("root")
      helper = production_for(document, "helper")
      chain = helper.fetch("expansion").fetch("include_chain")
      chain_files = chain.map { |entry| entry.fetch("file") }
      assert_equal [fragment.delete_prefix("#{directory}/")], chain_files

      diagnostics = StringIO.new
      result = invoke(["diagnose", "--mode=extended", "--format=json", root], stdout: diagnostics)
      assert_equal 0, result.fetch(:status)
      assert_equal true, JSON.parse(diagnostics.string).fetch("success")

      rejected = invoke(["-C", root])
      assert_equal 1, rejected.fetch(:status)
      assert_match(/includes require extended mode/, rejected.fetch(:stderr))
    end
  end

  def test_explain_samples_and_errors_use_the_same_resolver
    with_include_grammar do |root, _fragment, directory|
      explanation = StringIO.new
      result = invoke(["explain", "--mode=extended", "--format=json", root], stdout: explanation)
      assert_equal 0, result.fetch(:status)
      assert_kind_of Hash, JSON.parse(explanation.string)

      samples = StringIO.new
      result = invoke(["samples", "--mode=extended", "--count=1", root], stdout: samples)
      assert_equal 0, result.fetch(:status)
      assert_equal 1, samples.string.lines.length

      messages = File.join(directory, "grammar.messages")
      result = invoke(["errors", "--mode=extended", "--update=#{messages}", root])
      assert_equal 0, result.fetch(:status)
      assert File.file?(messages)
    end
  end

  private

  def with_include_grammar
    Dir.mktmpdir("ibex-cli-includes") do |directory|
      root = File.join(directory, "root.y")
      fragment = File.join(directory, "fragment.y")
      File.write(root, "class P\ninclude \"fragment.y\"\nrule\nstart: helper\nend\n")
      File.write(fragment, "fragment\nrule\nhelper: TOKEN\nend\n")
      yield root, fragment, directory
    end
  end

  def production_for(document, lhs_name)
    symbols = document.fetch("symbols").to_h { |symbol| [symbol.fetch("id"), symbol.fetch("name")] }
    document.fetch("productions").find { |production| symbols.fetch(production.fetch("lhs")) == lhs_name }
  end

  def invoke(arguments, stdout: StringIO.new)
    stderr = StringIO.new
    status = Ibex::CLI.start(arguments, stdout: stdout, stderr: stderr)
    { status: status, stderr: stderr.string }
  end
end
