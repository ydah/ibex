# frozen_string_literal: true

require_relative "test_helper"
require "ibex/table_artifact"

# Changes one value of a small table and reads the place and the reason in the error.
class TableArtifactTableErrorsTest < Minitest::Test
  # States: 7. Terminals: 0 to 3. Nonterminals: 4 and 5. Productions: 4.
  SOURCE = "class T\ntoken A B\nrule\ns: s A t | \nt: B | A B\nend\n"
  STATUSES = %i[accepted rejected exhausted].freeze
  DEFAULTS = {
    ["default_actions"] => { [nil] => "default_actions must contain one entry per state",
                             nil => "default_actions must be an array" },
    ["default_actions", 3] => { 0 => "default_actions[3] must be an error or reduction",
                                -6 => "default_actions[3] references a missing production", -5 => nil, -1 => nil,
                                "x" => "default_actions[3] must be an integer" }
  }.freeze
  PLAIN = {
    %w[actions] => { [] => "actions must be an object" },
    %w[actions encoding] => { "signed-row-displacement-v1" => "actions.encoding does not match table representation" },
    %w[actions extra] => { 1 => "actions contains unknown fields extra" },
    %w[actions rows] => { [[]] => "actions.rows must contain one row per state" },
    ["actions", "rows", 0, 0, "token_id"] => {
      -1 => "actions.rows[0][0].token_id must be at least 0",
      4 => "actions.rows[0][0].token_id must reference a terminal",
      2 => "actions.rows[0] must be sorted and unique", 3 => "actions.rows[0] must be sorted and unique"
    },
    ["actions", "rows", 1, 0, "code"] => { 2 => "actions.rows[1][0].code $eof cannot be shifted" },
    ["actions", "rows", 1, 1, "code"] => {
      0 => "actions.rows[1][1].code accept is only valid for $eof",
      8 => "actions.rows[1][1].code references a missing state", 7 => nil,
      -6 => "actions.rows[1][1].code references a missing production", -5 => nil, -1 => nil,
      "3" => "actions.rows[1][1].code must be an integer"
    },
    %w[gotos] => { nil => "gotos must be an object" },
    %w[gotos encoding] => { "row-displacement-v1" => "gotos.encoding does not match table representation" },
    %w[gotos rows] => { [] => "gotos.rows must contain one row per state" },
    ["gotos", "rows", 0, 0,
     "symbol_id"] => { 3 => "gotos.rows[0][0].symbol_id must reference a nonterminal", 5 => nil },
    ["gotos", "rows", 0, 0, "state"] => { 7 => "gotos.rows[0][0].state references a missing state", 6 => nil, 0 => nil,
                                          -1 => "gotos.rows[0][0].state must be at least 0" }
  }.merge(DEFAULTS).freeze
  COMPACT = {
    %w[actions encoding] => { "signed-sparse-rows-v1" => "actions.encoding does not match table representation" },
    %w[actions row_count] => {
      6 => "actions.row_count must equal state_count", 0 => "actions.row_count must be at least 1"
    },
    %w[actions column_count] => {
      0 => "actions.column_count must be at least 1", 3 => "actions[5] column exceeds column_count",
      5 => "actions.column_count does not match the canonical table width",
      nil => "actions.column_count does not match the canonical table width"
    },
    %w[actions offsets] => { [0] => "actions.offsets must contain one offset per state" },
    ["actions", "offsets", 0] => {
      nil => "actions.offsets[0] must be an integer", -1 => "actions.offsets[0] must be at least 0",
      1 => "actions[0] has a negative column"
    },
    %w[actions codes] => { [1] => "actions codes and checks must have equal length" },
    ["actions", "codes", 3] => {
      nil => "actions[3] value and check occupancy must match", 7 => nil,
      8 => "actions[3].code references a missing state"
    },
    ["actions", "checks", 0] => {
      7 => "actions.checks[0] references a missing state", -1 => "actions.checks[0] must be at least 0"
    },
    ["actions", "checks", 12] => { 0 => "actions[12] column must reference a terminal" },
    %w[gotos encoding] => { "sparse-rows-v1" => "gotos.encoding does not match table representation" },
    %w[gotos dense_width] => {
      5 => "gotos[5] column exceeds dense_width", 7 => "gotos.dense_width does not match the canonical table width"
    },
    ["gotos", "offsets", 0] => { 1 => "gotos[4] column must reference a nonterminal" },
    ["gotos", "values", 4] => {
      -1 => "gotos.values[4] must be at least 0", 6 => nil, 7 => "gotos[4].state references a missing state"
    },
    ["gotos", "offsets", 6] => { 1 => "gotos must use the canonical minimal row-displacement layout" }
  }.merge(DEFAULTS).freeze

  DOCUMENT = {
    %w[artifact_type] => { "other" => "artifact_type is unsupported" },
    %w[schema_version] => { 2 => "schema_version is unsupported" },
    %w[identity grammar_digest] => { "sha256:0" => "identity.grammar_digest must be a sha256 digest" },
    %w[payload source automaton_digest] => {
      nil => "payload.source.automaton_digest must be a sha256 digest",
      "sha256:#{'0' * 64}" => "payload.source must match root identity"
    },
    %w[payload table_format version] => { 5 => "payload.table_format.version must be 6" },
    %w[payload table_format goto_encoding] => {
      "sparse-rows-v2" => "payload.table_format encodings do not match representation"
    },
    %w[payload symbols] => { [] => "payload.symbols must not be empty" },
    ["payload", "symbols", 2, "name"] => {
      "B" => "payload.symbols names must be unique", "" => "payload.symbols[2].name must not be empty",
      "C" => "payload.tokens must exactly index terminal symbols"
    },
    ["payload", "symbols", 5, "kind"] => { "rule" => "payload.symbols[5].kind must be one of terminal, nonterminal" },
    ["payload", "symbols", 5, "display_name"] => { 1 => "payload.symbols[5].display_name must be a string", "" => nil },
    ["payload", "tokens", 0] => { 1 => "payload.tokens[0] must be an object" },
    %w[payload entry_states] => { [] => "payload.entry_states must not be empty" },
    ["payload", "entry_states", 0, "name"] => { "A" => "payload.entry_states[0].name must reference a nonterminal" },
    ["payload", "entry_states", 0, "state"] => { 7 => "payload.entry_states[0].state references a missing state" },
    ["payload", "productions", 0, "lhs"] => {
      -1 => "payload.productions[0].lhs must be at least 0",
      3 => "payload.productions[0].lhs must reference a nonterminal"
    },
    ["payload", "productions", 0, "rhs", 1] => {
      6 => "payload.productions[0].rhs[1] references a missing symbol", 5 => nil
    },
    ["payload", "productions", 3, "action_slot"] => {
      0 => "payload.productions[3].action_slot must equal production id",
      -1 => "payload.productions[3].action_slot must be at least 0"
    },
    %w[cost action_cells] => {
      1 => "cost.action_cells does not match actions", -1 => "cost.action_cells must be at least 0"
    },
    %w[cost goto_cells] => { 1 => "cost.goto_cells does not match gotos", -1 => "cost.goto_cells must be at least 0" }
  }.freeze

  def test_plain_tables = assert_errors(:plain, PLAIN, %w[payload tables])
  def test_compact_tables = assert_errors(:compact, COMPACT, %w[payload tables])
  def test_the_rest_of_the_document = assert_errors(:plain, DOCUMENT, [])

  def test_an_accepted_document_can_be_executed
    inputs = (0..4).flat_map { |length| [2, 3].repeated_permutation(length).to_a }
    %i[plain compact].each do |representation|
      text = Ibex::TableArtifact.build(automaton, representation: representation).dump
      accepted = changed_numbers(text).count do |document, path|
        next if error_of(document)

        executor = Ibex::TableArtifact::Executor.new(Ibex::TableArtifact::Document.new(document))
        inputs.each { |input| assert_includes STATUSES, executor.recognize(input, max_steps: 100).status, path.inspect }
      end
      assert_operator accepted, :>, 50
    end
  end

  def test_the_payload_must_agree_with_its_digest_and_its_size
    document = JSON.parse(Ibex::TableArtifact.build(automaton).dump)
    { ["identity", "payload_digest", "sha256:#{'0' * 64}"] =>
        "$.identity.payload_digest does not match the canonical payload",
      ["cost", "canonical_payload_bytes", 1] => "$.cost.canonical_payload_bytes does not match payload" }
      .each do |(part, name, value), message|
      changed = document.merge(part => document.fetch(part).merge(name => value))
      error = assert_raises(Ibex::TableArtifact::ValidationError) { Ibex::TableArtifact::Document.new(changed) }
      assert_equal message, error.message
    end
  end

  private

  def changed_numbers(text)
    numbers = [] #: Array[Array[untyped]]
    collect = lambda do |value, path|
      case value
      when Hash then value.each { |key, child| collect.call(child, [*path, key]) }
      when Array then value.each_with_index { |child, index| collect.call(child, [*path, index]) }
      when Integer, nil then numbers << path
      end
    end
    collect.call(JSON.parse(text).fetch("payload"), ["payload"])
    numbers.product([nil, *-7..8]).lazy.map do |path, value|
      document = JSON.parse(text)
      document.dig(*path[0...-1])[path.last] = value
      [document, path]
    end
  end

  def assert_errors(representation, changes, prefix)
    text = Ibex::TableArtifact.build(automaton, representation: representation).dump
    changes.each do |path, values|
      values.each do |value, message|
        changed = JSON.parse(text)
        *parents, last = prefix + path
        parents.reduce(changed) { |part, key| part.fetch(key) }[last] = value
        error = error_of(changed)
        message ? assert_equal(["$", *prefix, message].join("."), error, path.inspect) : assert_nil(error, path.inspect)
      end
    end
  end

  def error_of(document)
    payload = document.fetch("payload")
    document.fetch("identity")["payload_digest"] = Ibex::TableArtifact::Serializer.digest(payload)
    document.fetch("cost")["canonical_payload_bytes"] = Ibex::TableArtifact::Serializer.compact(payload).bytesize
    Ibex::TableArtifact::Document.new(document)
    nil
  rescue Ibex::TableArtifact::ValidationError => e
    e.message
  end

  def automaton
    grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(SOURCE, file: "t.y").parse).normalize
    Ibex::LALR::Builder.new(grammar).build
  end
end
