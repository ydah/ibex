# frozen_string_literal: true

require_relative "test_helper"
require "stringio"
require "tmpdir"

class CLISamplesTest < Minitest::Test
  def test_generates_deterministic_json_lines
    with_grammar do |grammar|
      first = StringIO.new
      second = StringIO.new
      arguments = [
        "samples", "--count=6", "--seed=12", "--max-tokens=7", "--max-expansions=1000", grammar
      ]

      assert_equal 0, run_cli(arguments, stdout: first)
      assert_equal 0, run_cli(arguments, stdout: second)
      assert_equal first.string, second.string
      samples = first.string.lines.map { |line| JSON.parse(line) }
      assert_equal 6, samples.length
      assert(samples.all? { |sample| sample.length <= 7 })
    end
  end

  def test_resumes_from_grammar_ir
    with_grammar do |grammar|
      json = StringIO.new
      assert_equal 0, run_cli(["--emit=grammar-ir", grammar], stdout: json)
      ir_path = "#{grammar}.json"
      File.write(ir_path, json.string)
      output = StringIO.new

      assert_equal 0, run_cli(["samples", "--from=grammar-ir", "--count=1", ir_path], stdout: output)
      assert_kind_of Array, JSON.parse(output.string)
    end
  end

  def test_each_option_changes_the_samples
    with_grammar do |grammar|
      File.write(grammar, "class P\ntoken A B C D E\nrule\ns: A t | B t C | t\nt: D | E t\nend\n")
      plain = outcome([grammar])
      options = %w[--rule=t --strategy=coverage --seed=1]
      results = [plain, *options.map { |option| outcome([option, grammar]) },
                 outcome(["--strategy=coverage", "--path-length=2", grammar])]
      assert_equal([0], results.map(&:first).uniq)
      assert_equal results, results.uniq
      assert_empty outcome(["--rule=t", grammar])[1].scan(/[ABC]/)
      assert_equal outcome(["--strategy=coverage", grammar]),
                   outcome(["--strategy=coverage", "--path-length=1", grammar])
      %w[0 3].each do |length|
        assert_equal [1, "", "invalid argument: --path-length=#{length} (--path-length must be 1 or 2)\n"],
                     outcome(["--path-length=#{length}", grammar])
      end
    end
  end

  def test_reads_each_kind_of_ir_and_rejects_the_other
    with_grammar do |grammar|
      plain = outcome([grammar])
      kinds = %w[grammar-ir automaton-ir]
      kinds.product(kinds).each do |kind, expected|
        json = StringIO.new
        assert_equal 0, run_cli(["--emit=#{kind}", grammar], stdout: json)
        File.write(path = "#{grammar}.json", json.string)
        wrong = [1, "", "#{path}:1:1: expected #{expected} input\n"]
        assert_equal kind == expected ? plain : wrong, outcome(["--from=#{expected}", path])
      end
    end
  end

  def test_shows_the_selected_warnings
    with_grammar do |grammar|
      File.write(grammar, "class P\ntoken A U\nrule\ns: A\nend\n")
      samples = outcome([grammar])[1]
      assert_equal [0, samples, ""], outcome(["--warnings=none", grammar])
      assert_equal [0, samples, "#{grammar}:2:1: warning: unused terminal U\n"], outcome(["--warnings=all", grammar])
      assert_equal [1, "", "#{grammar}:2:1: warning treated as error: unused terminal U\n"],
                   outcome(["--warnings=error", grammar])
    end
  end

  def test_the_help_states_the_defaults
    with_grammar do |grammar|
      File.write(grammar, "class P\nrule\ns: | s A | '(' s ')' s\nend\n")
      help = StringIO.new
      assert_equal 0, run_cli(["samples", "--help"], stdout: help)
      defaults = help.string.scan(/--([a-z-]+)=N .*\(default (\d+)\)/).map { |name, value| [name, Integer(value)] }
      assert_equal %w[count seed max-tokens max-depth max-expansions], defaults.map(&:first)

      defaults.each do |name, value|
        others = { "count" => [], "max-expansions" => ["--count=200000"] }.fetch(name, ["--count=40"])
        assert_equal outcome([*others, "--#{name}=#{value}", grammar]), outcome([*others, grammar]), name
        [value - 1, value + 1].each do |other|
          refute_equal outcome([*others, "--#{name}=#{other}", grammar]), outcome([*others, grammar]), name
        end
      end
    end
  end

  def test_invalid_option_values_state_the_reason
    {
      ["--count=0"] => "invalid argument: --count=0 (--count must be positive)",
      ["--count", "0"] => "invalid argument: --count (--count must be positive)",
      ["--warnings=unknown"] => "invalid argument: --warnings=unknown (unknown warning category unknown)"
    }.each do |arguments, message|
      errors = StringIO.new

      assert_equal 1, Ibex::CLI.start(["samples", *arguments, "grammar.y"], stdout: StringIO.new, stderr: errors)
      assert_equal "#{message}\n", errors.string
    end
  end

  def test_rejects_nonpositive_bounds
    with_grammar do |grammar|
      %w[--count=0 --max-expansions=0].each do |argument|
        errors = StringIO.new
        assert_equal 1, run_cli(["samples", argument, grammar], stderr: errors)
        assert_match(/invalid argument: #{Regexp.escape(argument)}/, errors.string)
      end
    end
  end

  private

  def with_grammar
    Dir.mktmpdir do |directory|
      path = File.join(directory, "list.y")
      File.write(path, "class List\nrule\nstart: ITEM | ITEM ',' start\nend\n")
      yield path
    end
  end

  def outcome(arguments)
    output = StringIO.new
    errors = StringIO.new
    [run_cli(["samples", *arguments], stdout: output, stderr: errors), output.string, errors.string]
  end

  def run_cli(arguments, stdout: StringIO.new, stderr: StringIO.new)
    Ibex::CLI.start(arguments, stdout: stdout, stderr: stderr)
  end
end
