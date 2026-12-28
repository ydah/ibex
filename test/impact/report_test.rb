# frozen_string_literal: true

require_relative "../test_helper"
require "json"
require "stringio"
require "tmpdir"

# Checks the parts of an impact report against each other and against the text of the grammars.
class ImpactReportTest < Minitest::Test
  NAMES = %w[s t u v].freeze
  LEVELS = %w[info low medium high critical].freeze

  def test_the_parts_of_a_report_agree
    seen = Hash.new(0)
    each_report do |sources, report|
      automaton = report.fetch("automaton")
      critical = [automaton.dig("conflicts", "added"), *automaton.values_at("unreachable", "unreachable_nonterminals")]
      levels = (report.fetch("symbols") + report.fetch("actions")).map { |entry| entry.fetch("severity") }
      levels += ["critical"] * critical.sum(&:length)

      assert_equal LEVELS.to_h { |level| [level, levels.count(level)] }, report.fetch("totals"), sources.inspect
      report.fetch("actions").each { |action| assert_place(sources, action, action: true) }
      seen[:actions] += report.fetch("actions").length
      seen[:edges] += report.fetch("symbols").sum { |symbol| assert_witness(sources, report, symbol) }
    end
    assert_operator seen.values_at(:actions, :edges).min, :>, 20, seen.inspect
  end

  def test_a_minimum_severity_keeps_the_entries_from_that_level
    each_report do |sources, report|
      LEVELS.each do |level|
        kept = LEVELS.drop(LEVELS.index(level))
        filtered = report(sources, "--severity=#{level}")
        %w[symbols actions].each do |part|
          expected = report.fetch(part).select { |entry| kept.include?(entry.fetch("severity")) }
          assert_equal expected, filtered.fetch(part), [level, sources].inspect
        end
      end
    end
  end

  def test_a_report_does_not_depend_on_the_place_of_the_files
    source = "class P\ntoken A B\nrule\ns: t A { x }\nt: B | A\nend\n"
    reports = Array.new(2) do
      Dir.mktmpdir("ibex-impact") do |directory|
        paths = %w[old.y new.y].map { |name| File.join(directory, name) }
        [source, source.sub("t A {", "t A B {")].zip(paths) { |text, path| File.write(path, text) }
        coverage = %w[one.json two.json].map.with_index do |name, index|
          File.join(directory, name).tap { |path| File.write(path, coverage(paths.last, matching: index.zero?)) }
        end
        impact(*paths, *coverage.map { |path| "--coverage=#{path}" })
      end
    end

    reports.first.each { |name, part| assert_equal part, reports.last.fetch(name), name }
    assert_equal [{ "path" => "one.json", "productions" => [0] }], reports.first.dig("coverage", "reports")
    assert_equal ["two.json: coverage grammar digest does not match the analysis input; report ignored"],
                 reports.first.fetch("warnings")
    digests = reports.first.fetch("grammar_digest").values
    assert_equal 2, digests.grep(/\Asha256:\h{64}\z/).uniq.length
  end

  private

  # An action is at its brace, and an edge is at the alternative.
  def assert_place(sources, entry, action: false)
    line, column = entry.fetch("loc").fetch_values("line", "column")
    lhs, rhs = entry.fetch("production").split(" -> ", 2)
    text = sources.last.lines.fetch(line - 1)
    assert_equal "#{lhs}:", text[/\A\w+:/]
    found = action ? text[0...(column - 1)].split(/[:|]/).last : text[(column - 1)..].split(/[|{]/, 2).first
    assert_equal [rhs, action], [found.strip, text[column - 1] == "{"]
  end

  def assert_witness(sources, report, symbol)
    witness = symbol.fetch("witness")
    return 0 if witness.empty?

    path = [*witness.map { |edge| edge.fetch("from") }, symbol.fetch("symbol")]
    assert_equal(path.drop(1), witness.map { |edge| edge.fetch("to") })
    assert_includes report.fetch("seeds").map { |seed| seed.fetch("symbol") }, path.first
    witness.each do |edge|
      assert_place(sources, edge)
      assert_empty edge.values_at("from", "to") - edge.fetch("production").split
    end
    witness.length
  end

  def each_report
    random = Random.new(9)
    40.times do
      rules = NAMES.to_h { |name| [name, alternatives(random)] }
      sources = [rules, rules.merge(NAMES.sample(random: random) => alternatives(random))].map { |each| source(each) }
      yield sources, report(sources)
    end
  end

  def alternatives(random)
    Array.new(random.rand(1..3)) { Array.new(random.rand(1..3)) { (%w[A B] + NAMES).sample(random: random) } }.uniq
  end

  def source(rules)
    lines = rules.map do |name, list|
      "#{name}: #{list.map { |items| "#{items.join(' ')} { result = val }" }.join(' | ')}\n"
    end
    "class P\ntoken A B\nrule\n#{lines.join}end\n"
  end

  def report(sources, *options)
    Dir.mktmpdir("ibex-impact") do |directory|
      paths = %w[old.y new.y].map { |name| File.join(directory, name) }
      sources.zip(paths) { |text, path| File.write(path, text) }
      impact(*options, *paths)
    end
  end

  def impact(*arguments)
    output = StringIO.new
    errors = StringIO.new
    Ibex::CLI.start(["impact", "--format=json", *arguments], stdout: output, stderr: errors)
    JSON.parse(output.string)
  rescue JSON::ParserError
    flunk errors.string
  end

  def coverage(path, matching:)
    document = "#{path}.json"
    Ibex::CLI.start([path, "--emit=automaton-ir", "-o", document], stdout: StringIO.new, stderr: StringIO.new)
    automaton = Ibex::IR::Serialize.load(File.read(document))
    digest = matching ? automaton.grammar_digest : "sha256:#{'0' * 64}"
    JSON.generate(Ibex::Coverage::Report.new(
      grammar_digest: digest, table_format_version: 1, state_count: automaton.states.length,
      production_count: automaton.grammar.productions.length, sessions: 1, event_count: 2,
      state_hits: {}, production_hits: { 1 => 1, 0 => 1 }
    ).to_h)
  end
end
