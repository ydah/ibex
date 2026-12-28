# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/verifiable_bundles"
require "tmpdir"

class VerifiableGenerationBundleClaimsTest < Minitest::Test
  include Ibex::TestSupport::VerifiableBundles

  SOURCE = "class BundleParser\ntoken ITEM\nrule\nstart: ITEM\nend\n"

  def test_every_claim_about_the_table_must_match_the_table
    Dir.mktmpdir("ibex-verifiable-bundle") do |directory|
      sources = artifact_sources(bundle(directory, SOURCE).render)
      other = "sha256:#{'0' * 64}"
      { %w[table logical_path] => "table/other.json", %w[table artifact_digest] => other,
        %w[table payload_digest] => other, %w[table representation] => "plain",
        %w[ir grammar digest] => other, %w[ir automaton digest] => other }.each do |path, claim|
        report = JSON.parse(sources.fetch(:verification_report))
        report.dig(*path[0...-1])[path.last] = claim
        assert_equal "(verification-bundle):1:1: invalid bundle: #{path.join('.')} mismatch",
                     bundle_error(sources, report)
      end
    end
  end

  def test_the_manifest_must_name_the_size_of_the_report_and_one_parser
    Dir.mktmpdir("ibex-verifiable-bundle") do |directory|
      sources = artifact_sources(bundle(directory, SOURCE).render)
      report = JSON.parse(sources.fetch(:verification_report))

      assert_nil bundle_error(sources, report)
      message = bundle_error(sources, report) { |entries| entries.last["bytesize"] += 1 }
      assert_includes message, "verification report manifest bytesize mismatch"
      message = bundle_error(sources, report) { |entries| entries.reject! { |entry| entry["kind"] == "parser" } }
      assert_includes message, "manifest must list exactly one parser artifact"
    end
  end

  def test_a_published_file_cannot_change
    Dir.mktmpdir("ibex-verifiable-bundle") do |directory|
      artifacts = bundle(directory, SOURCE).publish.to_h { |artifact| [artifact.kind, artifact.path] }
      assert Ibex::VerifiableGenerationBundle.validate_file(artifacts.fetch(:manifest))

      File.write(artifacts.fetch(:parser), "# changed\n", mode: "a")
      error = assert_raises(Ibex::Error) do
        Ibex::VerifiableGenerationBundle.validate_file(artifacts.fetch(:manifest))
      end
      assert_includes error.message, "artifact bytesize mismatch for #{artifacts.fetch(:parser)}"
    end
  end

  private

  # Signs the report again and lists it in the manifest, so that only the claim itself can be wrong.
  def bundle_error(sources, report)
    resign_report!(report)
    source = Ibex::TableArtifact::Serializer.dump(report)
    manifest = JSON.parse(sources.fetch(:manifest))
    entry = manifest.fetch("artifacts").find { |artifact| artifact.fetch("kind") == "verification_report" }
    entry.update("sha256" => Digest::SHA256.hexdigest(source), "bytesize" => source.bytesize)
    yield manifest.fetch("artifacts") if block_given?
    Ibex::VerificationReport.validate_bundle(
      manifest_source: JSON.generate(manifest), report_source: source, table_source: sources.fetch(:parser_table)
    )
    nil
  rescue Ibex::VerificationReport::ValidationError => e
    e.message
  end
end
