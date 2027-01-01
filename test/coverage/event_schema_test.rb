# frozen_string_literal: true

require_relative "../test_helper"
require_relative "../support/json_corruptions"
require "ibex/coverage"
require "ibex/runtime/event_jsonl_tracer"
require "json_schemer"
require "stringio"

# The published schema decides which events the coverage reader has to accept.
class CoverageEventSchemaTest < Minitest::Test
  SCHEMA = JSONSchemer.schema(
    JSON.parse(File.read(File.expand_path("../../schema/runtime-event-v1.schema.json", __dir__)))
  )
  EDGES = [
    "x" * 256, "x" * 257, [0] * 17, [0] * 18, [[0] * 18],
    *[17, 18].map { |size| Array.new(size) { |n| [n.to_s, 0] }.to_h },
    { "a" => "x" * 257 }, { "line" => 1 }, { "line" => [0] * 18 }, { "line" => 1, "unavailable" => "x" },
    { "unavailable" => "x" }, { "unavailable" => 1 }, 1, 2
  ].freeze
  TOKEN = { "state" => 1, "token_id" => 2, "token" => "A", "value" => { "a" => [1] }, "location" => nil }.freeze
  EVENTS = {
    "start" => { "driver" => "pull", "initial_state" => 0, "table_format_version" => 3, "grammar_digest" => "x",
                 "state_count" => 3, "production_count" => 2 },
    "shift" => TOKEN.merge("from_state" => 0),
    "reduce" => { "production_id" => 0, "lhs" => 5, "rhs_length" => 0, "pre_state" => 0, "post_state" => 0,
                  "goto_state" => 1, "result" => 1.5, "location" => { "line" => 1 } },
    "error" => TOKEN.merge("reason" => "syntax"),
    "recover" => TOKEN.merge("from_state" => 0, "reason" => "semantic"),
    "discard" => TOKEN.merge("reason" => "recovery"),
    "accept" => { "state" => 1, "result" => nil, "reason" => "table" },
    "reject" => TOKEN.merge("reason" => "no_recovery_state"),
    "cst_built" => { "descendant_count" => 1, "full_width" => 0, "contains_error" => false },
    "cst_fallback" => { "reason" => "memo_budget", "limit" => 0, "observed" => 0 },
    "cst_reuse" => { "stage" => "lexical", "reused_tokens" => 0, "token_count" => 0, "reused_ratio" => 0.0 }
  }.freeze
  GRAMMAR = <<~GRAMMAR
    class CoverageTree
    pragma cst
    token NUM PLUS
    lexer
      skip /[[:space:]]+/
      NUM /[0-9]+/
      PLUS '+'
    end
    rule
    start: expression
    expression: NUM PLUS NUM
    end
  GRAMMAR

  def test_the_reader_accepts_what_the_schema_accepts
    assert_equal SCHEMA.value.dig("properties", "event", "enum"), EVENTS.keys
    results = EVENTS.flat_map do |name, data|
      document = { "ibex_runtime_event" => "runtime-event", "schema_version" => 1, "sequence" => 1, "event" => name,
                   "data" => data }
      variants(document).map do |variant|
        valid = SCHEMA.valid?(variant)
        assert_equal valid, readable?(variant), JSON.generate(variant)
        valid
      end
    end
    assert_equal [false, true], results.uniq.sort_by(&:to_s)
  end

  def test_coverage_of_a_parser_that_builds_syntax_trees
    parser_class = generate
    output = StringIO.new
    ["1 + 2", "1 + +", "3 + 4"].each do |text|
      parser = parser_class.new
      Ibex::Runtime::EventJSONLTracer.attach(parser, io: output)
      parser.parse_with_syntax(text)
    end
    events = output.string.lines.map { |line| JSON.parse(line).fetch("event") }
    after_reject = events.drop(events.index("reject") + 1)

    # The tree of rejected input is built after the last event of the parse.
    assert_equal %w[cst_built start], after_reject.first(2)
    report = collect(output.string)
    assert_equal [3, events.length], [report.sessions, report.event_count]
    assert_equal events.count("reduce"), report.production_hits.values.sum
  end

  def test_positions_of_syntax_tree_events
    events = [["start", 1], ["accept", 2], ["cst_fallback", 3], ["cst_reuse", 4], ["start", 1], ["cst_built", 2],
              ["reject", 3]]
    report = collect(stream(events))
    assert_equal [2, 7], [report.sessions, report.event_count]

    { [["cst_built", 1]] => "1:1: event appears outside a parse session",
      [["start", 1], ["accept", 2], ["shift", 3]] => "3:1: event appears outside a parse session",
      [["start", 1], ["accept", 2], ["cst_reuse", 1]] => "3:1: expected event sequence 3, got 1",
      [["start", 1], ["cst_built", 2]] => "1:1: event stream ended before accept, reject, or error",
      [["start", 1], ["start", 1]] => "1:1: event stream ended before accept, reject, or error",
      [["start", 2]] => "1:1: start event sequence must be 1" }.each do |sequence, message|
      assert_equal "events:#{message}", assert_raises(Ibex::Error) { collect(stream(sequence)) }.message
    end
  end

  private

  def variants(document)
    corrupted = [document]
    Ibex::TestSupport::JSONCorruptions.each(document) { |_place, _name, variant| corrupted << variant }
    replaced = document.fetch("data").keys.product(EDGES).map do |key, value|
      document.merge("data" => document.fetch("data").merge(key => value))
    end
    corrupted + replaced
  end

  def readable?(document)
    Ibex::Coverage::EventStream.each_io(StringIO.new(JSON.generate(document)), source: "events") { nil }
    true
  rescue Ibex::Error
    false
  end

  def collect(source)
    collector = Ibex::Coverage::Collector.new
    Ibex::Coverage::EventStream.each_io(StringIO.new(source), source: "events") do |document, line|
      collector.consume(document, source: "events", line: line)
    end
    collector.finish(source: "events")
  end

  def stream(events)
    events.map do |name, sequence|
      data = EVENTS.fetch(name)
      data = data.merge("grammar_digest" => "sha256:#{'a' * 64}") if name == "start"
      "#{JSON.generate('ibex_runtime_event' => 'runtime-event', 'schema_version' => 1, 'sequence' => sequence,
                       'event' => name, 'data' => data)}\n"
    end.join
  end

  def generate
    ast = Ibex::Frontend::Parser.new(GRAMMAR, file: "tree.y").parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
    namespace = Module.new
    namespace.module_eval(Ibex::Codegen::Ruby.new(automaton).generate, "coverage_tree.rb")
    namespace.const_get(:CoverageTree)
  end
end
