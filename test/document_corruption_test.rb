# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/json_corruptions"
require "ibex/coverage"
require "ibex/table_artifact"
require "ibex/runtime/event_jsonl_tracer"
require "stringio"
require "yaml"

# Changes one place at a time in each kind of document that Ibex reads. A reader must reject the document and name the
# place, or the change must be one of those in the fixture, which lists every change that gives another valid document.
class DocumentCorruptionTest < Minitest::Test
  FIXTURE = File.expand_path("fixtures/document_corruptions/accepted.yml", __dir__)
  GRAMMAR = File.read(File.expand_path("fixtures/document_corruptions/grammar.y", __dir__))
  TABLES = File.read(File.expand_path("fixtures/document_corruptions/tables.y", __dir__))
  EXPECTATIONS = File.read(File.expand_path("fixtures/document_corruptions/expectations.y", __dir__))
  NODES = File.read(File.expand_path("fixtures/document_corruptions/nodes.y", __dir__))
  WARNINGS = File.read(File.expand_path("fixtures/document_corruptions/warnings.y", __dir__))

  def test_grammar
    plain = GRAMMAR.sub("pragma cst\n", "").sub(" @node Num(value)", "")
    check("grammar", [GRAMMAR, plain, WARNINGS].map { |source| dump(grammar(source)) }) { |json| validate_ir(json) }
  end

  def test_lexer
    check("lexer", [GRAMMAR, WARNINGS].map { |source| dump(grammar(source).lexer) }) { |json| validate_ir(json) }
  end

  def test_automaton
    documents = %i[lalr ielr].map { |algorithm| automaton(algorithm) }
    documents << automaton(:ielr, source: EXPECTATIONS, entry_isolation: true)
    check("automaton", documents.map { |value| dump(value) }, except: /\Agrammar\b/) { |json| validate_ir(json) }
  end

  def test_table_artifact
    %i[compact plain].each do |representation|
      documents = [automaton, automaton(source: NODES)].map do |value|
        Ibex::TableArtifact.build(value, representation: representation).dump
      end
      check("#{representation} table artifact", documents, except: /\Aidentity\b|canonical_payload_bytes/) do |json|
        Ibex::TableArtifact.load(seal(json))
      end
    end
  end

  def test_coverage_report
    document = {
      ibex_coverage: Ibex::Coverage::Report::IDENTIFIER, schema_version: Ibex::Coverage::Report::SCHEMA_VERSION,
      grammar_digest: "sha256:#{'a' * 64}", table_format_version: 6, totals: { states: 5, productions: 3 },
      sessions: 2, events: 30, state_hits: [{ id: 0, count: 2 }, { id: 3, count: 4 }],
      production_hits: [{ id: 1, count: 4 }]
    }
    check("coverage report", [JSON.generate(document)], place: false) do |json|
      Ibex::Coverage::Report.from_h(JSON.parse(json), source: "coverage.json")
    end
  end

  def test_runtime_events
    check("runtime event", runtime_events, except: /\A(?!data\b|event\b)/, place: false) do |json|
      Ibex::Coverage::RuntimeEventValidator.valid?(JSON.parse(json)) || raise(Ibex::Error, "invalid event")
    end
  end

  private

  def check(name, documents, except: nil, place: true, &reader)
    accepted = Hash.new { |hash, key| hash[key] = [] }
    documents.each do |json|
      reader.call(json)
      Ibex::TestSupport::JSONCorruptions.each(JSON.parse(json)) do |path, change, document|
        next if except&.match?(path)

        reader.call(JSON.generate(document))
        accepted[path] |= [change]
      rescue Ibex::Error => e
        assert_names_place(e.message, "#{name}: #{path} #{change}") if place
      end
    end
    expected = YAML.safe_load_file(FIXTURE).fetch(name)
    assert_equal expected, accepted.sort.to_h.transform_values(&:sort), "accepted changes of the #{name}"
  end

  # A changed value can make another place wrong, but the message always names one.
  def assert_names_place(message, label)
    assert_match(/\$|IR type|ibex_ir|schema_version|section/, message, label)
    refute_includes message, "invalid IR structure", label
  end

  def grammar(source)
    ast = Ibex::Frontend::Parser.new(source, file: "document.y", mode: :extended).parse
    Ibex::Normalizer.new(ast, mode: :extended).normalize
  end

  def automaton(algorithm = :lalr, source: TABLES, **options)
    Ibex::LALR::Builder.new(grammar(source), algorithm: algorithm, **options).build
  end

  def dump(value) = Ibex::IR::Serialize.dump(value)
  def validate_ir(json) = Ibex::IR::Validator.validate(json)

  # The digests and the size would otherwise reject every change before the validator looks at the place.
  def seal(json)
    document = JSON.parse(json)
    payload = document["payload"]
    return json unless payload.is_a?(Hash)

    digests = { "payload" => payload, "cst_metadata" => payload["cst"], "recovery_metadata" => payload["recovery"] }
    document["identity"].update(digests.to_h do |key, value|
      ["#{key}_digest", value && Ibex::TableArtifact::Serializer.digest(value)]
    end)
    if document["cost"].is_a?(Hash) && document["cost"].key?("canonical_payload_bytes")
      document["cost"]["canonical_payload_bytes"] = Ibex::TableArtifact::Serializer.compact(payload).bytesize
    end
    JSON.generate(document)
  end

  def runtime_events
    namespace = Module.new
    source = File.read(File.expand_path("fixtures/document_corruptions/events.y", __dir__))
    generated = Ibex::Codegen::Ruby.new(Ibex::LALR::Builder.new(grammar(source)).build).generate
    namespace.module_eval(generated, "events.rb", 1)
    output = StringIO.new
    inputs = [[[:A, "x"], [";", { q: [1, 2.5, nil] }], [:B, Object.new], [:BAD, 1], [:A, 2], [";", 3]], [[:BAD, 1]]]
    inputs.each do |tokens|
      parser = namespace.const_get(:Events).new
      Ibex::Runtime::EventJSONLTracer.attach(parser, io: output)
      parser.parse_tokens(tokens)
    rescue Ibex::Runtime::ParseError
      next
    end
    output.string.lines.uniq do |line|
      event = JSON.parse(line)
      [event["event"], *event["data"].values_at("reason", "value", "result").map(&:class)]
    end
  end
end
