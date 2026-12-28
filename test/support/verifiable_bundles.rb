# frozen_string_literal: true

require "ibex/verifiable_generation_bundle"

module Ibex
  module TestSupport
    # Builds the table, parser, report, and manifest of a grammar, and signs a changed report again.
    module VerifiableBundles
      private

      def bundle(directory, source)
        value = automaton(source)
        Ibex::VerifiableGenerationBundle.new(
          value,
          wrapper_path: File.join(directory, "parser.rb"),
          wrapper_source: Ibex::Codegen::Ruby.new(value).generate,
          table_path: File.join(directory, "parser.tables.ibex.json"),
          report_path: File.join(directory, "parser.verification.ibex.json"),
          manifest_path: File.join(directory, "manifest.ibex.json"),
          source_records: source_records(directory, source),
          manifest_options: { "table" => "compact" }
        )
      end

      def source_records(directory, source)
        path = File.join(directory, "grammar.y")
        File.binwrite(path, source)
        [Ibex::GenerationInput.new(path, source)]
      end

      def automaton(source)
        ast = Ibex::Frontend::Parser.new(source, file: "grammar.y").parse
        Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
      end

      def artifact_sources(artifacts)
        artifacts.to_h { |artifact| [artifact.kind, artifact.content] }
      end

      def artifacts_by_kind(artifacts)
        artifacts.to_h { |artifact| [artifact.kind, artifact] }
      end

      def resign_report!(document)
        document.delete("evidence_digest")
        document["evidence_digest"] = Ibex::TableArtifact::Serializer.digest(document)
      end
    end
  end
end
