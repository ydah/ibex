# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/json_corruptions"
require "ibex/verifiable_generation_bundle"
require "ibex/ir/validator"
require "json_schemer"
require "tmpdir"

# Changes one place at a time and signs the report again, so that only the check of that place can reject it.
class VerificationReportCorruptionTest < Minitest::Test
  SCHEMA_PATH = File.expand_path("../schema/verification-report-v1.schema.json", __dir__)
  # The schema does not describe which checks a profile runs, or that the paths of the inputs count up.
  BEYOND_SCHEMA = %w[input.files outcome.executed_checks outcome.executed_checks.*
                     outcome.requested_checks outcome.requested_checks.*].freeze

  def test_the_validator_accepts_what_the_schema_accepts
    schema = JSONSchemer.schema(JSON.parse(File.read(SCHEMA_PATH)))
    stricter = []
    reports.each do |report|
      assert accepted?(sign(report))
      Ibex::TestSupport::JSONCorruptions.each(report) do |path, change, document|
        next if path == "evidence_digest"

        case [accepted?(sign(document)), schema.valid?(document)]
        when [true, false] then flunk "the schema rejects #{path} #{change}"
        when [false, true] then stricter |= [path]
        end
      end
      refute accepted?(report.merge("evidence_digest" => "sha256:#{'0' * 64}"))
    end

    assert_equal BEYOND_SCHEMA, stricter.sort
  end

  def test_a_report_cannot_claim_fewer_or_more_checks_than_its_profile
    passed, _strict, exhausted, violated = reports
    fewer = JSON.parse(JSON.generate(passed))
    fewer["outcome"].values_at("requested_checks", "executed_checks").each(&:pop)
    checked = JSON.parse(JSON.generate(exhausted))
    checked["outcome"]["executed_checks"] = checked["outcome"]["requested_checks"]
    found = JSON.parse(JSON.generate(exhausted))
    found["outcome"]["violations"] = violated["outcome"]["violations"]

    { "outcome.requested_checks" => fewer, "outcome.executed_checks" => checked,
      "outcome.violations" => found }.each do |path, document|
      error = assert_raises(Ibex::VerificationReport::ValidationError) do
        Ibex::VerificationReport.validate(JSON.generate(sign(document)))
      end
      assert_includes error.message, "#{path} mismatch"
    end
  end

  private

  def accepted?(document)
    Ibex::VerificationReport.validate(JSON.generate(document))
    true
  rescue Ibex::VerificationReport::ValidationError => e
    assert_match(/\A\(verification-report\):1:1: invalid report: \S/, e.message)
    false
  end

  def sign(document)
    copy = document.dup
    files = copy.dig("input", "files") if copy["input"].is_a?(Hash)
    if files && copy["input"].key?("digest") && copy["input"]["digest"].to_s.start_with?("sha256:")
      copy["input"] = copy["input"].merge("digest" => Ibex::TableArtifact::Serializer.digest(files))
    end
    unsigned = copy.except("evidence_digest")
    copy.merge("evidence_digest" => Ibex::TableArtifact::Serializer.digest(unsigned))
  end

  def reports
    Dir.mktmpdir("ibex-report-corruption") do |directory|
      path = File.join(directory, "grammar.y")
      File.binwrite(path, "class P\ntoken ITEM\nrule\nstart: items\nitems: items ITEM |\nend\n")
      input = Ibex::GenerationInput.new(path, File.binread(path))
      ast = Ibex::Frontend::Parser.new(File.read(path), file: "grammar.y").parse
      sound = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
      damaged = JSON.parse(Ibex::IR::Serialize.dump(sound))
      damaged.fetch("states").find { |state| state.fetch("items").length > 1 }.fetch("items").shift
      faulty = Ibex::IR::Validator.validate(JSON.generate(damaged))
      [[sound, {}], [sound, { strict: true }], [sound, { max_states: 1 }], [faulty, {}]].map do |automaton, options|
        canonical = Ibex::VerificationReport.canonical_automaton(automaton, source_records: [input])
        JSON.parse(Ibex::VerificationReport.render(
                     canonical, table: Ibex::TableArtifact.build(canonical), source_records: [input],
                                table_path: "parser.tables.ibex.json", **options
                   ))
      end
    end
  end
end
