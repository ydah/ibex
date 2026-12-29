# frozen_string_literal: true

require_relative "test_helper"
require "json_schemer"
require "stringio"
require "tempfile"

class CLIMigrationTest < Minitest::Test
  SCHEMA = JSON.parse(File.read(File.expand_path("../schema/migration-check-v1.schema.json", __dir__)))

  def test_migrate_check_emits_versioned_json_and_status
    Tempfile.create(["migration", ".y"]) do |grammar|
      grammar.write("class Legacy < Racc::Parser\nrule\nstart: TOKEN\nend\n")
      grammar.flush
      output = StringIO.new
      status = Ibex::CLI.start(
        ["migrate-check", "--format=json", grammar.path],
        stdout: output,
        stderr: StringIO.new
      )
      document = JSON.parse(output.string)

      assert_equal 1, status
      assert_equal false, document.fetch("compatible")
      assert_equal "racc.runtime_superclass", document.fetch("findings").first.fetch("code")
      assert_empty JSONSchemer.schema(SCHEMA).validate(document).to_a
    end
  end

  def test_migrate_check_accepts_a_compatible_grammar
    Tempfile.create(["migration", ".y"]) do |grammar|
      grammar.write("class Compatible\nrule\nstart: TOKEN\nend\n")
      grammar.flush
      output = StringIO.new

      assert_equal 0, Ibex::CLI.start(["migrate-check", grammar.path], stdout: output, stderr: StringIO.new)
      assert_includes output.string, "compatible with the checked racc migration surface"
    end
  end

  def test_migrate_harness_writes_atomically_after_a_successful_check
    Tempfile.create(["migration", ".y"]) do |grammar|
      Tempfile.create(["migration-harness", ".rb"]) do |output|
        grammar.write("class Compatible\nrule\nstart: TOKEN\nend\n")
        grammar.flush
        status = Ibex::CLI.start(
          ["migrate-harness", "-o", output.path, grammar.path],
          stdout: StringIO.new,
          stderr: StringIO.new
        )

        assert_equal 0, status
        source = File.read(output.path)
        assert_includes source, 'PARSER_CLASS = "Compatible"'
        assert_includes source, "executes both generated parsers"
      end
    end
  end

  def test_migrate_harness_adds_sentences_of_the_grammar
    Tempfile.create(["migration", ".y"]) do |grammar|
      grammar.write("class Compatible\nconvert\n  WORD ':word'\nend\nrule\nstart: WORD ',' NUMBER\nend\n")
      grammar.flush
      output = StringIO.new
      errors = StringIO.new

      assert_equal 0, Ibex::CLI.start(["migrate-harness", "--samples=2", grammar.path], stdout: output, stderr: errors)
      tokens = %q([[:word, "WORD"], [',', ','], [:NUMBER, "NUMBER"]])
      assert_includes output.string, <<~RUBY
        CASES = [
          { name: "sample 1", tokens: #{tokens} }
        ].freeze
      RUBY
      assert_equal 1, Ibex::CLI.start(["migrate-harness", "--samples=0", grammar.path], stdout: output, stderr: errors)
      assert_includes errors.string, "--samples must be positive"
    end
  end

  def test_migrate_harness_adds_inputs_that_the_grammar_rejects
    Tempfile.create(["migration", ".y"]) do |file|
      source = "class Compatible\nrule\nlist: | list ITEM ','\nend\n"
      file.write(source)
      file.flush
      output = StringIO.new

      assert_equal 0, Ibex::CLI.start(["migrate-harness", "--samples=2", "--invalid=5", file.path], stdout: output)
      names = output.string.scan(/name: "(\w+ \d+)", tokens/).flatten
      assert_equal ["sample 1", "sample 2", *(1..5).map { |number| "invalid #{number}" }], names
      grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "g.y").parse).normalize
      rejected = output.string.lines.grep(/"invalid/).map do |line|
        line.scan(/, ("ITEM"|',')\]/).flatten.map { |token| token.delete('"') }
      end
      assert_equal 5, rejected.uniq.length
      refute(rejected.any? { |tokens| Ibex::Analysis::Recognizer.new(grammar).accept?(tokens) })
    end
  end

  def test_migrate_harness_refuses_a_grammar_that_does_not_pass_the_check
    { "class P < Racc::Parser\nrule\ns: A\nend\n" => 1, "class P\nrule\ns: ) A\nend\n" => 1,
      "class P\nrule\ns: A { Racc::X }\nend\n" => 0 }.each do |source, expected|
      Tempfile.create(["migration", ".y"]) do |grammar|
        grammar.write(source)
        grammar.flush
        output = StringIO.new
        errors = StringIO.new
        status = Ibex::CLI.start(["migrate-harness", grammar.path], stdout: output, stderr: errors)

        assert_equal expected, status, source
        assert_equal expected.zero?, errors.string.empty?
        assert_includes errors.string, "grammar must pass migrate-check before harness generation" if expected == 1
        assert_equal expected.zero?, output.string.include?("PARSER_CLASS")
      end
    end
  end

  def test_migrate_harness_does_not_overwrite_its_grammar
    Tempfile.create(["migration", ".y"]) do |grammar|
      source = "class Compatible\nrule\nstart: TOKEN\nend\n"
      grammar.write(source)
      grammar.flush
      errors = StringIO.new
      status = Ibex::CLI.start(
        ["migrate-harness", "-o", grammar.path, grammar.path],
        stdout: StringIO.new,
        stderr: errors
      )

      assert_equal 1, status
      assert_includes errors.string, "grammar and harness output paths must be distinct"
      assert_equal source, File.read(grammar.path)
    end
  end
end
