# frozen_string_literal: true

require_relative "../test_helper"
require "json_schemer"
require "stringio"
require "tmpdir"

class AcceptConflictTest < Minitest::Test
  CYCLE = "class P\nrule\ns: s | A\nend\n"
  LIST = "class P\nrule\ns: s B | A | s\nend\n"

  def test_accepting_and_reducing_is_a_counted_shift_reduce_conflict
    { CYCLE => 1, LIST => 2 }.each do |source, count|
      %i[slr lalr ielr lr1].each do |algorithm|
        automaton = build(source, algorithm)
        state = automaton.states.fetch(automaton.entry_states.fetch("s")).gotos.values.first
        conflict = automaton.states.fetch(state).conflicts.find { |candidate| candidate[:symbol] == "$eof" }

        assert_equal count, automaton.conflict_summary.fetch(:sr)
        assert_equal [state, :shift], [conflict.fetch(:shift_to), conflict.dig(:resolution, :chose)]
        assert_equal({ type: :accept }, automaton.states.fetch(state).actions.fetch(0))
        assert_predicate Ibex::Verify::Verifier.new(automaton, strict: true).verify, :valid?
      end
    end
  end

  def test_a_conflict_on_the_end_of_input_must_name_its_own_state
    automaton = build(CYCLE, :lalr)
    document = JSON.parse(Ibex::IR::Serialize.dump(automaton))
    state = document.fetch("states").find { |candidate| candidate.fetch("conflicts").any? }
    state.fetch("conflicts").first["shift_to"] = 0
    altered = Ibex::IR::Serialize.load(JSON.generate(document))

    assert_equal ["V8"], Ibex::Verify::Verifier.new(altered).verify.violations.map(&:id).uniq
  end

  def test_commands_describe_the_conflict
    Dir.mktmpdir do |directory|
      path = File.join(directory, "cycle.y")
      File.write(path, CYCLE)

      assert_includes run_cli("explain", path), "- accept\n     - reduce by production 0"
      assert_includes run_cli("check", "--ambiguity", path), "Result: ambiguous"
      assert_equal 0, JSON.parse(run_cli("fix", path)).dig("candidate_space", "precedence_declaration", "enumerated")
      assert_empty explain_schema.validate(JSON.parse(run_cli("explain", "--format=json", path))).to_a
    end
  end

  private

  def build(source, algorithm)
    grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "cycle.y").parse).normalize
    Ibex::LALR::Builder.new(grammar, algorithm: algorithm).build
  end

  def run_cli(*arguments)
    output = StringIO.new
    Ibex::CLI.start(arguments, stdout: output, stderr: StringIO.new)
    output.string
  end

  def explain_schema
    JSONSchemer.schema(Pathname.new(File.expand_path("../../schema/explain-v1.schema.json", __dir__)))
  end
end
