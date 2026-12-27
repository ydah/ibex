# frozen_string_literal: true

require_relative "test_helper"
require "stringio"
require "tmpdir"

class CLIExplainSelectionTest < Minitest::Test
  def test_selector_searches_only_matching_conflicts
    source = <<~GRAMMAR
      class P
      token NUM
      expect 4
      rule
      expr: expr '+' expr
          | expr '*' expr
          | NUM
      end
    GRAMMAR
    automaton = build_automaton(source)
    state = automaton.states.find { |candidate| candidate.conflicts.length > 1 }
    token = state.conflicts.first.fetch(:symbol)
    calls = []
    search = Object.new
    outcome = not_found_outcome
    search.define_singleton_method(:call) { outcome }
    factory = lambda do |_automaton, selected_state, conflict, **_options|
      calls << [selected_state.id, conflict.fetch(:symbol)]
      search
    end

    with_grammar(source) do |path|
      Ibex::LALR::ConflictSearch.stub(:new, factory) do
        result = invoke(["explain", "--format=json", "--state=#{state.id}", "--token=#{token}", path])
        document = JSON.parse(result.fetch(:stdout))
        assert_equal document.dig("summary", "matched_conflicts"), calls.length
        assert(calls.all? { |state_id, symbol| state_id == state.id && symbol == token })
      end
    end
  end

  def test_a_conflict_in_an_unreachable_state_is_marked
    source = "class P\nprechigh\nleft LOW\nright A\nleft '('\npreclow\nrule\n" \
             "s: f '(' | '(' e = LOW | = LOW | B\ne: f f B | | A\nf: f '*' | = LOW | A\nend\n"

    with_grammar(source) do |path|
      document = JSON.parse(invoke(["explain", "--format=json", path]).fetch(:stdout))
      marks = document.fetch("conflicts").to_h { |conflict| [conflict.fetch("state"), conflict["reachable"]] }
      report = "#{path}.output"
      invoke(["-v", "-O", report, "-o", "#{path}.rb", path])

      assert_equal({ 0 => nil, 2 => false, 8 => false }, marks)
      assert_match(/never reaches state 8/, invoke(["explain", "--state=8", path]).fetch(:stdout))
      assert_match(/^Unreachable states: 2, .*\b8\b/, File.read(report))
    end
  end

  def test_empty_selection_does_not_construct_counterexample_search
    source = <<~GRAMMAR
      class P
      token NUM
      expect 1
      rule
      expr: expr expr | NUM
      end
    GRAMMAR
    calls = 0
    factory = lambda do |*_arguments, **_options|
      calls += 1
      raise "counterexample search must not be constructed"
    end

    with_grammar(source) do |path|
      Ibex::LALR::Counterexample.stub(:new, factory) do
        result = invoke(["explain", "--format=json", "--state=0", "--token=NUM", path])
        assert_equal 0, result.fetch(:status), result.fetch(:stderr)
        assert_empty JSON.parse(result.fetch(:stdout)).fetch("conflicts")
      end
    end
    assert_equal 0, calls
  end

  private

  def not_found_outcome
    {
      status: :not_found, result: nil, explored: 0, exhausted: false,
      bounds: { max_tokens: 32, max_configurations: 50_000 }
    }
  end

  def build_automaton(source)
    ast = Ibex::Frontend::Parser.new(source, file: "explain-selection.y").parse
    Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
  end

  def invoke(arguments)
    stdout = StringIO.new
    stderr = StringIO.new
    status = Ibex::CLI.start(arguments, stdout: stdout, stderr: stderr)
    { status: status, stdout: stdout.string, stderr: stderr.string }
  end

  def with_grammar(source)
    Dir.mktmpdir("ibex-explain-selection") do |directory|
      path = File.join(directory, "grammar.y")
      File.write(path, source)
      yield path
    end
  end
end
