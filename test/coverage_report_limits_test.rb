# frozen_string_literal: true

require_relative "test_helper"
require "ibex/coverage/report"
require "tmpdir"

# Each value of a coverage report is tried at its limits, and merged reports are counted again.
class CoverageReportLimitsTest < Minitest::Test
  Report = Ibex::Coverage::Report
  MAX_COUNT = Report::MAX_COUNT
  VALID = {
    grammar_digest: "sha256:#{'a' * 64}", table_format_version: 6, state_count: 3, production_count: 2, sessions: 2,
    event_count: 10, state_hits: { 2 => 4, 0 => 6 }, production_hits: { 1 => 10 }
  }.freeze
  ACCEPTED = {
    state_count: [3, Report::MAX_TOTAL], production_count: [2, Report::MAX_TOTAL], sessions: [1, 10],
    event_count: [10, MAX_COUNT], table_format_version: [1, MAX_COUNT], state_hits: [{}, { 0 => 10 }],
    production_hits: [{}, { 0 => 1, 1 => 9 }]
  }.freeze
  REJECTED = {
    grammar_digest: ["a" * 64, "sha256:#{'A' * 64}", "sha256:#{'a' * 63}", "sha256:#{'a' * 64}\n", nil],
    table_format_version: [0, 6.0, "6", MAX_COUNT + 1], state_count: [2, 0, Report::MAX_TOTAL + 1],
    production_count: [1, -1, Report::MAX_TOTAL + 1], sessions: [0, 11, nil], event_count: [9, 1, MAX_COUNT + 1],
    state_hits: [{ 3 => 1 }, { -1 => 1 }, { 0 => 0 }, { 0 => 11 }, { "0" => 1 }, { 0 => 6, 1 => 5 }],
    production_hits: [{ 2 => 1 }, { 0 => 0 }, { 0 => 11 }, { 0 => 1.0 }]
  }.freeze

  def test_values_at_their_limits
    ACCEPTED.each { |name, values| values.each { |value| assert report(name => value).frozen?, "#{name}: #{value}" } }
    REJECTED.each do |name, values|
      values.each { |value| assert_raises(ArgumentError, "#{name}: #{value.inspect}") { report(name => value) } }
    end
  end

  def test_the_smallest_totals
    least = { state_count: 1, production_count: 0, state_hits: { 0 => 1 }, production_hits: {} }
    assert_equal [1, 0], report(**least).to_h.fetch("totals").values_at("states", "productions")
    { state_count: "state total", production_count: "production total" }.each do |name, title|
      error = assert_raises(ArgumentError) { report(**least, name => least.fetch(name) - 1) }
      assert_equal "#{title} must be between #{least.fetch(name)} and #{Report::MAX_TOTAL}", error.message
    end
  end

  def test_a_saved_report_is_the_same
    Dir.mktmpdir do |directory|
      path = File.join(directory, "coverage.json")
      File.write(path, report.to_json)

      loaded = Report.load_file(path)
      assert_equal report.to_h, loaded.to_h
      assert_equal [0, 2], loaded.state_hits.keys

      File.binwrite(path, "\"\xFF\"")
      error = assert_raises(Ibex::Error) { Report.load_file(path) }
      assert_equal "#{path}:1:1: coverage document is not valid UTF-8", error.message
      File.write(path, " " * (Report::MAX_DOCUMENT_BYTES + 1))
      error = assert_raises(Ibex::Error) { Report.load_file(path) }
      assert_equal "#{path}:1:1: coverage document exceeds #{Report::MAX_DOCUMENT_BYTES} bytes", error.message
    end
  end

  def test_a_document_that_fills_the_limit_is_read
    Dir.mktmpdir do |directory|
      path = File.join(directory, "coverage.json")
      File.write(path, report.to_json.ljust(Report::MAX_DOCUMENT_BYTES))
      assert_equal report.to_h, Report.load_file(path).to_h

      File.write(path, report.to_json.sub('"sessions": 2', '"sessions": NaN'))
      assert_match(/:1:1: invalid coverage JSON: /, assert_raises(Ibex::Error) { Report.load_file(path) }.message)
    end
  end

  def test_the_reason_of_a_refused_document
    { ["totals"] => { [] => "coverage totals must be an object",
                      { "states" => 3 } => "coverage totals have unknown or missing fields" },
      %w[totals states] => { "3" => "state hit id is outside the declared total",
                             2 => "state hit id is outside the declared total" },
      ["state_hits"] => { {} => "state_hits must be an array" },
      ["state_hits", 0] => { 1 => "state hit must be an object" },
      ["state_hits", 1, "id"] => { 0 => "state hits must have unique, ascending integer ids",
                                   3 => "state hit id is outside the declared total" },
      ["state_hits", 0, "id"] => { -1 => "state hits must have unique, ascending integer ids" },
      ["production_hits", 0, "count"] => { 0 => "production hit count must be positive",
                                           "1" => "production hit count must be positive",
                                           (MAX_COUNT + 1) => "production hit count must be positive" } }
      .each do |path, values|
      values.each do |value, message|
        document = JSON.parse(report.to_json)
        (path.length == 1 ? document : document.dig(*path[0...-1]))[path.last] = value
        error = assert_raises(Ibex::Error, path.inspect) { Report.from_h(document, source: "c.json") }
        assert_equal "c.json:1:1: #{message}", error.message
      end
    end
  end

  def test_a_merged_count_may_reach_the_limit
    all = MAX_COUNT - 10
    most = report(event_count: all, state_hits: { 0 => all }, production_hits: {})
    small = report(state_hits: { 0 => 10 }, production_hits: { 1 => 10 })
    merged = Report.merge([most, small])
    assert_equal [MAX_COUNT, { 0 => MAX_COUNT }], [merged.event_count, merged.state_hits]

    error = assert_raises(ArgumentError) { Report.merge([merged, small]) }
    assert_equal "merged events exceed the supported count", error.message
  end

  def test_merged_reports_add_every_count
    other = report(sessions: 3, event_count: 7, state_hits: { 1 => 2, 2 => 1 }, production_hits: { 0 => 7 })
    merged = [report, other, report].permutation.map { |reports| Report.merge(reports).to_h }.uniq

    assert_equal(
      [report(sessions: 7, event_count: 27, state_hits: { 0 => 12, 1 => 2, 2 => 9 },
              production_hits: { 0 => 7, 1 => 20 }).to_h], merged
    )
    assert_equal report.to_h, Report.merge([report]).to_h
  end

  def test_reports_that_cannot_be_merged
    { grammar_digest: "sha256:#{'b' * 64}", table_format_version: 5, state_count: 4,
      production_count: 3 }.each do |name, value|
      error = assert_raises(ArgumentError) { Report.merge([report, report, report(name => value)]) }
      assert_equal "coverage reports have different #{name}", error.message
    end
    assert_raises(ArgumentError) { Report.merge([]) }
    assert_raises(ArgumentError) { Report.merge([report(event_count: MAX_COUNT), report]) }
  end

  private

  def report(**changes) = Report.new(**VALID, **changes)
end
