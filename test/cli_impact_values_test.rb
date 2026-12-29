# frozen_string_literal: true

require_relative "test_helper"
require "json"
require "tmpdir"

# The numbers and the sets of the reports are worked out by hand.
class CLIImpactValuesTest < Minitest::Test
  BEFORE = "class P\ntoken A B C\nprechigh\nleft A\nleft B\npreclow\nrule\ns: s A s | s B s | t\nt: C\nend\n"
  AFTER = "class P\ntoken A B C UNUSED\nprechigh\nleft B\nleft A\npreclow\nrule\n" \
          "s: s A s | s B s | s C s | t\nt: C |\nu: A\nend\n"
  # `d` follows `s` at a distance of two and refers to it at a distance of one.
  CHAIN = "class P\nrule\nr: d\nd: c X | s Y\nc: s\ns: S\nend\n"

  def test_the_sets_of_both_versions_are_compared
    symbols = impact([BEFORE, AFTER]).fetch("symbols").to_h { |symbol| [symbol.fetch("symbol"), symbol] }

    assert_equal %w[A B s t u], symbols.keys
    assert_equal({ "first" => change(%w[A B]), "follow" => change(%w[C]),
                   "nullable" => { "before" => false, "after" => true } }, symbols.fetch("s").fetch("sets"))
    assert_equal({ "first" => change([]), "follow" => change(%w[C]),
                   "nullable" => { "before" => false, "after" => true } }, symbols.fetch("t").fetch("sets"))
    assert_equal({ "first" => change(%w[A]), "follow" => change([]), "nullable" => nil },
                 symbols.fetch("u").fetch("sets"))
    assert_equal([%w[metadata precedence]] * 2, symbols.values_at("A", "B").map { |symbol| symbol.fetch("kinds") })
  end

  def test_the_automata_of_both_versions_are_compared
    before, after = [BEFORE, AFTER].map { |source| build(source).states.length }
    automaton = impact([BEFORE, AFTER]).fetch("automaton")

    refute_equal before, after
    assert_equal({ "before" => before, "after" => after, "delta" => after - before }, automaton.fetch("states"))
    assert_equal ["u"], automaton.fetch("unreachable_nonterminals")
    assert_empty impact([AFTER, AFTER]).fetch("automaton").fetch("unreachable_nonterminals")
    assert_equal ["u"], impact([AFTER], "--symbol=t").fetch("automaton").fetch("unreachable_nonterminals")
  end

  def test_a_baseline_removes_only_its_own_conflicts_from_the_total
    Dir.mktmpdir("ibex-impact-baseline") do |directory|
      baseline = File.join(directory, "baseline.json")
      report = impact([BEFORE, AFTER])
      conflicts = report.fetch("automaton").fetch("conflicts").fetch("added").map { |conflict| conflict.fetch("id") }
      File.write(baseline, JSON.generate("schema_version" => 1, "conflicts" => conflicts.take(2)))
      filtered = impact([BEFORE, AFTER], "--baseline=#{baseline}")

      assert_operator conflicts.length, :>, 2
      assert_equal(conflicts.drop(2), filtered.fetch("automaton").fetch("conflicts").fetch("added").map do |conflict|
        conflict.fetch("id")
      end)
      assert_equal report.fetch("totals").fetch("critical") - 2, filtered.fetch("totals").fetch("critical")
    end
  end

  def test_a_known_conflict_does_not_fail_the_gate
    Dir.mktmpdir("ibex-impact-gate") do |directory|
      Dir.chdir(directory) do
        File.write("before.y", BEFORE)
        File.write("after.y", AFTER)
        gate = lambda do |*options|
          Ibex::CLI.start(["impact", *options, "--fail-on=new_conflict", "before.y", "after.y"], stdout: StringIO.new)
        end

        assert_equal 1, gate.call
        assert_equal 0, gate.call("--baseline=known.json", "--update-baseline")
        assert_equal 0, gate.call("--baseline=known.json")
        File.write("known.json", JSON.generate("schema_version" => 1, "conflicts" => []))
        assert_equal 1, gate.call("--baseline=known.json")
      end
    end
  end

  def test_the_nearest_way_to_a_symbol_is_reported
    distances = %w[reference follow follow,reference].to_h do |kinds|
      report = impact([CHAIN], "--symbol=s", "--kind=#{kinds}", "--severity=info")
      [kinds, report.fetch("symbols").to_h { |symbol| symbol.values_at("symbol", "distance") }]
    end

    assert_equal({ "c" => 1, "d" => 1, "r" => 2, "s" => 0 }, distances.fetch("reference"))
    distances.fetch("follow,reference").each do |name, distance|
      assert_equal distances.values_at("reference", "follow").filter_map { |found| found[name] }.min, distance, name
    end
  end

  def test_symbols_with_equal_sets_are_left_out
    before = "class P\ntoken A B C\nrule\ns: x | n A\nx: B\nn: C\ngone:\nend\n"
    after = before.sub("n: C", "n: C | n C").sub("gone:\n", "")
    report = impact([before, after], "--algorithm=slr", "--severity=info")
    sets = report.fetch("symbols").to_h { |symbol| symbol.values_at("symbol", "sets") }

    assert_equal "slr", report.fetch("algorithm")
    assert_equal %w[gone n s], sets.keys
    assert_equal({ "first" => change([]), "follow" => change([]),
                   "nullable" => { "before" => true, "after" => false } }, sets.fetch("gone"))
    assert_equal({ "first" => change([]), "follow" => change(%w[C]), "nullable" => nil }, sets.fetch("n"))
    assert_equal({ "first" => change([]), "follow" => change([]), "nullable" => nil }, sets.fetch("s"))
    assert_empty report.fetch("automaton").fetch("unreachable_nonterminals")
  end

  def test_a_baseline_has_the_conflicts_between_reductions
    Dir.mktmpdir("ibex-impact-baseline") do |directory|
      baseline = File.join(directory, "baseline.json")
      source = "class P\nrule\ns: y | x\ny: B\nx: B\nend\n"
      report = impact([source], "--symbol=x", "--baseline=#{baseline}", "--update-baseline")

      assert_equal ["reduce_reduce:$eof:x->B|y->B"], JSON.parse(File.read(baseline)).fetch("conflicts")
      assert_empty report.fetch("automaton").fetch("conflicts").fetch("added")
    end
  end

  def test_the_coverage_of_the_affected_productions_is_reported
    Dir.mktmpdir("ibex-impact-coverage") do |directory|
      grammar = File.join(directory, "grammar.y")
      built = File.join(directory, "automaton.json")
      File.write(grammar, "class P\nrule\ns: x | y\nx: A\ny: B\nend\n")
      assert_equal 0, Ibex::CLI.start(["--emit=automaton-ir", "--output-file=#{built}", grammar])
      automaton = Ibex::IR::Validator.validate(File.read(built))
      paths = { "one" => { 0 => 1, 2 => 3 }, "two" => { 3 => 1 } }.map do |name, hits|
        File.join(directory, "#{name}.json").tap { |path| File.write(path, coverage(automaton, hits).to_json) }
      end
      report = run_impact("--symbol=x", *paths.map { |path| "--coverage=#{path}" }, grammar)

      assert_equal({ "status" => "matched", "reports" => [{ "path" => "one.json", "productions" => [0, 2] }] },
                   report.fetch("coverage"))
    end
  end

  private

  def coverage(automaton, hits)
    Ibex::Coverage::Report.new(
      grammar_digest: automaton.grammar_digest, table_format_version: 1, state_count: automaton.states.length,
      production_count: automaton.grammar.productions.length, sessions: 1, event_count: 9, state_hits: {},
      production_hits: hits
    )
  end

  def change(added, removed = []) = { "added" => added, "removed" => removed }

  def build(source)
    Ibex::LALR::Builder.new(Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "p.y").parse).normalize).build
  end

  def impact(sources, *options)
    Dir.mktmpdir("ibex-impact") do |directory|
      paths = sources.each_with_index.map do |source, index|
        File.join(directory, "#{index}.y").tap { |path| File.write(path, source) }
      end
      run_impact(*options, *paths)
    end
  end

  def run_impact(*arguments)
    output = StringIO.new
    errors = StringIO.new
    assert_equal 0, Ibex::CLI.start(["impact", *arguments], stdout: output, stderr: errors), errors.string
    JSON.parse(output.string)
  end
end
