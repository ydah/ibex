# frozen_string_literal: true

require_relative "test_helper"

# Each constructor names the fact that it rejects, and the text report shows the facts of the JSON report.
class ConfigurationExplanationInputsTest < Minitest::Test
  C = Ibex::Configuration
  NAME = "parser.algorithm"
  KEY = C::Registry.fetch(NAME)
  OTHER = C::Registry.fetch("grammar.mode")
  LOCATION = Ibex::Location.new(file: "g.y", line: 3, column: 4)

  def test_evidence_and_recordings_reject_every_wrong_fact
    assert_rejected("configuration evidence key must be a Configuration::Key") { evidence(key: NAME) }
    assert_rejected("unknown configuration evidence source: :env") { evidence(source: :env) }
    assert_rejected("unknown configuration evidence status: :maybe") { evidence(status: :maybe) }
    assert_rejected("configuration evidence location must be an Ibex::Location") { evidence(location: "g.y:3:4") }
    assert_rejected("configuration evidence reason must not be empty") { evidence(reason: "") }
    assert_rejected(/parser\.algorithm/) { evidence(value: :glr) }
    assert_rejected("unknown configuration recording state: :lost") { C::Recording.new(:lost, "r") }
    assert_rejected("configuration recording reason must not be empty") { C::Recording.new(:recorded, "") }
  end

  def test_inputs_reject_every_wrong_fact
    assert_rejected("unknown configuration input kind: :tables") { input(kind: :tables) }
    ["", nil].each do |path|
      assert_rejected("configuration input path must be a non-empty String") { input(path: path, files: ["g.y"]) }
    end
    ["g.y", [], ["g.y", ""], ["g.y", 1]].each do |files|
      assert_rejected("configuration input files must be non-empty Strings") { input(files: files) }
    end
    assert_rejected("configuration input facts must be Hash values") { input(evidence: []) }
    assert_rejected("configuration input keys must be Strings") { input(grammar_values: { NAME.to_sym => :lalr }) }
    assert_rejected(/unknown/) { input(recordings: { "parser.color" => C::Recording.new(:recorded, "r") }) }
    assert_rejected("configuration location for #{NAME} has no grammar value") do
      input(grammar_locations: { NAME => LOCATION })
    end
    [[evidence(key: OTHER, value: :extended)], ["ielr"], evidence].each do |entries|
      assert_rejected("configuration evidence for #{NAME} has the wrong key") { input(evidence: { NAME => entries }) }
    end
  end

  def test_reports_reject_values_of_other_types
    recording = C::Recording.new(:recorded, "r")
    value = C::Report.new(input).explanations.find { |entry| entry.value.key.equal?(KEY) }.value
    assert_rejected("conflict record requires a Configuration::Conflict") { C::ConflictRecord.new(:lalr) }
    assert_rejected("configuration report input must be a Configuration::Input") { C::Report.new({}) }
    assert_rejected(/unknown/) { C::Report.new(input, cli: { "parser.color" => 1 }) }
    assert_rejected("explanation value must be a Configuration::Value") do
      C::Explanation.new(:lalr, evidence: [], recording: recording)
    end
    assert_rejected("explanation recording must be a Configuration::Recording") do
      C::Explanation.new(value, evidence: [], recording: "r")
    end
    [evidence(key: OTHER, value: :extended), "ielr"].each do |entry|
      assert_rejected("explanation evidence has the wrong key") do
        C::Explanation.new(value, evidence: [entry], recording: recording)
      end
    end
  end

  def test_text_shows_the_same_facts_as_json
    facts = input(kind: :grammar_ir, schema_version: 5, grammar_values: { NAME => :ielr },
                  grammar_locations: { NAME => LOCATION }, evidence: { NAME => [evidence(location: LOCATION)] },
                  recordings: { NAME => C::Recording.new(:recorded, "stored in the IR") })
    { {} => "ok", { NAME => :lalr } => "conflict" }.each do |cli, status|
      report = C::Report.new(facts, cli: cli)
      json = JSON.parse(report.dump)

      assert_equal({ "kind" => "grammar-ir", "path" => "g.y", "files" => ["g.y"], "schema_version" => 5 },
                   json["input"])
      assert_equal [1, status], json.values_at("schema_version", "status")
      assert_equal expected_text(json, report), report.render_text
    end
  end

  private

  def expected_text(json, report)
    lines = ["configuration status=#{json['status']} (static-no-user-code): g.y"]
    json["configuration"].zip(report.explanations) do |entry, explanation|
      value = explanation.value
      lines << "#{entry['key']}=#{entry['value'].nil? ? 'null' : entry['value']} owner=#{value.key.owner_name} " \
               "origin=#{value.origin.label} policy=#{value.key.policy} #{entry['selection']} #{entry['conformance']}"
      lines << "  recording=#{explanation.recording.state}: #{entry['recording']['reason']}"
      lines.concat(entry["evidence"].map { |fact| evidence_text(fact) })
    end
    lines.concat(report.conflicts.map { |conflict| "conflict: #{conflict.message}" }).join("\n") << "\n"
  end

  def evidence_text(fact)
    place = " at #{fact['location'].values_at('file', 'line', 'column').join(':')}" if fact["location"]
    "  #{fact['status']} #{fact['source']}=#{fact['value']}#{place}: #{fact['reason']}"
  end

  def assert_rejected(message, &block)
    error = assert_raises(ArgumentError, Ibex::Error, &block)
    message.is_a?(Regexp) ? assert_match(message, error.message) : assert_equal(message, error.message)
  end

  def evidence(key: KEY, source: :grammar, value: :ielr, status: :accepted, reason: "declared", location: nil)
    C::Evidence.new(key, source: source, value: value, status: status, reason: reason, location: location)
  end

  def input(kind: :grammar_source, path: "g.y", files: [path], **facts)
    C::Input.new(kind: kind, path: path, files: files, **facts)
  end
end
