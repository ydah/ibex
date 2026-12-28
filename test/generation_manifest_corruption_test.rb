# frozen_string_literal: true

require_relative "test_helper"
require_relative "support/json_corruptions"
require "json_schemer"

# Changes one place at a time and corrects the digest of the inputs, so that only the check of that place can reject it.
class GenerationManifestCorruptionTest < Minitest::Test
  Artifact = Struct.new(:kind, :path, :content)
  SCHEMA_PATH = File.expand_path("../schema/generation-manifest-v1.schema.json", __dir__)

  # The schema does not describe that the root is the first input.
  BEYOND_SCHEMA = %w[input.root input.files input.files.* input.files.*.path].freeze

  def test_the_validator_accepts_what_the_schema_accepts
    schema = JSONSchemer.schema(JSON.parse(File.read(SCHEMA_PATH)), regexp_resolver: "ecma")
    differences = Hash.new { |hash, key| hash[key] = [] }
    Ibex::TestSupport::JSONCorruptions.each(manifest) do |path, _change, document|
      document = sign(document) unless path == "input.sha256"
      kind = { [true, false] => :looser, [false, true] => :stricter }[[accepted?(document), schema.valid?(document)]]
      differences[kind] |= [path] if kind
    end

    assert_equal({ stricter: BEYOND_SCHEMA }, differences)
  end

  private

  def accepted?(document)
    Ibex::GenerationManifest.validate(JSON.generate(document), verify_artifacts: false)
    true
  rescue Ibex::Error => e
    assert_match(/\A\(manifest\):1:1: invalid generation manifest: \S/, e.message)
    refute_match(/undefined method|no implicit conversion/, e.message)
    false
  end

  def sign(document)
    files = document["input"].is_a?(Hash) && document["input"]["files"]
    return document unless files.is_a?(Array) && files.all?(Hash) && document["input"].key?("sha256")

    entries = files.map { |file| file.values_at("path", "sha256", "bytesize").map { |value| "#{value}\0" }.join }
    document.merge("input" => document["input"].merge("sha256" => Digest::SHA256.hexdigest(entries.join)))
  end

  def manifest
    artifacts = [Artifact.new(:parser, "/parser.rb", "parser"), Artifact.new(:rbs, "/parser.rbs", "")]
    sources = [{ "path" => "/grammar.y", "sha256" => "1" * 64, "bytesize" => 3 },
               { "path" => "/part.y", "sha256" => "2" * 64, "bytesize" => 0 }]
    options = { "table" => "compact", "configuration" => { "mode" => nil } }
    JSON.parse(Ibex::GenerationManifest.render(artifacts, source_records: sources, options: options))
  end
end
