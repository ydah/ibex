# frozen_string_literal: true

require_relative "test_helper"
require "json"
require "stringio"
require "tmpdir"

# A grammar, its grammar IR and its automaton IR are three forms of one input.
class CLIInputFormsTest < Minitest::Test
  GRAMMAR = "class A\nrule\ns: s '+' t | t\nt: N? M\nu: N\nend\n"
  OTHER = "class A\nrule\ns: s '+' t | t\nt: M\nu: N\nend\n"
  EXTENDED = "--mode=extended"
  WARNING = "g.y:5:1: warning: unreachable nonterminal u\n"
  MIXED = "(cli):1:1: --algorithm cannot be combined with Automaton IR analysis input\n"

  def setup
    @directory = Dir.mktmpdir("ibex-forms")
    { "g.y" => GRAMMAR, "other.y" => OTHER }.each do |path, source|
      File.write(File.join(@directory, path), source)
      %w[grammar automaton].each do |form|
        output = "#{File.basename(path, '.y')}-#{form}.json"
        assert_equal 0, invoke(EXTENDED, "--warnings=none", "--emit=#{form}-ir", "-o", output, path).first
      end
    end
  end

  def teardown
    FileUtils.remove_entry(@directory)
  end

  def test_the_samples_are_the_same
    options = %w[--seed=3 --count=4 --rule=t --strategy=coverage --path-length=2 --warnings=none]
    samples = invoke("samples", EXTENDED, *options, "g.y")

    assert_equal [0, "[\"M\"]\n[\"N\",\"M\"]\n[\"M\"]\n[\"N\",\"M\"]\n", ""], samples
    assert_equal samples, invoke("samples", "--from=grammar-ir", *options, "g-grammar.json")
    assert_equal samples, invoke("samples", "--from=automaton-ir", *options, "g-automaton.json")
    refute_equal samples[1], invoke("samples", EXTENDED, "--warnings=none", "g.y")[1]
  end

  def test_the_messages_are_the_same
    messages = invoke("errors", "--list", "--warnings=none", EXTENDED, "g.y")

    assert_equal [0, ""], messages.values_at(0, 2)
    assert_equal messages, invoke("errors", "--list", "--warnings=none", "--from=grammar-ir", "g-grammar.json")
    assert_equal messages, invoke("errors", "--list", "--warnings=none", "--from=automaton-ir", "g-automaton.json")
  end

  def test_another_form_than_the_named_one_is_rejected
    [%w[samples], %w[errors --list]].each do |command|
      { "grammar-ir" => "g-automaton.json", "automaton-ir" => "g-grammar.json" }.each do |form, path|
        assert_equal [1, "", "#{path}:1:1: expected #{form} input\n"], invoke(*command, "--from=#{form}", path)
      end
    end
  end

  def test_the_warnings_are_selected
    [%w[samples], %w[errors --list]].each do |command|
      assert_equal [0, WARNING], invoke(*command, EXTENDED, "--warnings=all", "g.y").values_at(0, 2)
      assert_equal [1, "", WARNING.sub("warning", "warning treated as error")],
                   invoke(*command, EXTENDED, "--warnings=error", "g.y")
    end
    status = invoke("errors", "--list", "-S", "--warnings=none", EXTENDED, "g.y").last
    assert_equal "ibex: reading g.y\nibex: building lalr automaton\n", status
  end

  def test_the_comparisons_accept_every_form
    forms = %w[g.y g-grammar.json g-automaton.json]
    forms.product(forms).each do |left, right|
      report = JSON.parse(invoke("equiv", EXTENDED, "--map=s=s", left, right)[1])
      assert_equal [true, { "s" => "s" }], report.values_at("structural_identity", "rule_map")
      changes = JSON.parse(invoke("diff", EXTENDED, left, right)[1])
      assert_empty changes.values_at("rules", "symbols").flat_map(&:values).flatten
    end
    assert_equal [1, "", MIXED], invoke("equiv", EXTENDED, "--algorithm=lr1", "g-automaton.json", "g.y")
    assert_equal [1, "", MIXED], invoke("equiv", EXTENDED, "--right-algorithm=lr1", "g.y", "g-automaton.json")
  end

  def test_the_text_of_a_difference_names_the_input
    status, output, errors = invoke("equiv", "--format=text", EXTENDED, "g.y", "other.y")

    assert_equal [1, ""], [status, errors]
    assert_equal ["result=difference", 'witness=["N", "M"]'], output.lines(chomp: true).first(2)
  end

  def test_a_verification_compares_the_supplied_grammar
    ["g-automaton.json", "g.y"].each do |input|
      assert_equal [0, "result=valid algorithm=lalr1\n", ""],
                   invoke("verify", "--format=text", EXTENDED, "--grammar=g-grammar.json", input)
      assert_equal [1, "", "other-grammar.json:1:1: Grammar IR does not match the automaton's embedded grammar\n"],
                   invoke("verify", EXTENDED, "--grammar=other-grammar.json", input)
      assert_equal [1, "", "g-automaton.json:1:1: --grammar requires Grammar IR\n"],
                   invoke("verify", EXTENDED, "--grammar=g-automaton.json", input)
    end
  end

  def test_the_text_of_a_report_without_a_safe_proposal
    File.write(File.join(@directory, "merged.y"),
               "class A\nrule\ns: A t D | B u D | A u E | B t E\nt: C\nu: C\nend\n")

    assert_equal [1, <<~TEXT, ""], invoke("fix", "--format=text", "merged.y")
      result=no_safe_proposal proposals=0
      rejected: construct with ielr (bounded_language_or_tree_difference)
      rejected: construct with lr1 (bounded_language_or_tree_difference)
      Bounded search is not a proof of equivalence.
    TEXT
  end

  def test_a_proposal_must_exist
    source = "class A\nrule\ne: e '+' e | N\nend\n"
    path = File.join(@directory, "ambiguous.y")
    File.write(path, source)

    assert_equal [1, "", "(fix):1:1: no matching applyable safe proposal\n"],
                 invoke("fix", "--apply=FX999", "ambiguous.y")
    assert_equal source, File.read(path)
    assert_equal 0, invoke("fix", "--apply=FX001", "ambiguous.y").first
    assert_equal 0, invoke("ambiguous.y", "--warnings=error", "-o", "ambiguous.rb").first
  end

  private

  def invoke(*arguments)
    output = StringIO.new
    errors = StringIO.new
    status = Dir.chdir(@directory) { Ibex::CLI.start(arguments, stdout: output, stderr: errors) }
    [status, output.string, errors.string]
  end
end
