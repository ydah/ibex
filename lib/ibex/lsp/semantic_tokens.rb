# frozen_string_literal: true

module Ibex
  module LSP
    # Classifies the tokens of one document for highlighting. It reads tokens, not the AST, so the colors stay in a
    # grammar with a syntax error. Actions and user code have no classification because they are not grammar notation.
    class SemanticTokens
      TYPES = %w[
        keyword class function enumMember parameter variable string regexp number comment
      ].freeze #: Array[String]
      MODIFIERS = %w[declaration].freeze #: Array[String]
      SEGMENTS = { line_comment: "comment", block_comment: "comment", user_code_marker: "keyword" }
                 .freeze #: Hash[Symbol, String]

      # @rbs (DocumentStore store, String path) -> void
      def initialize(store, path)
        @store = store
        @path = path
      end

      # The LSP encoding: five integers for each token, with a position relative to the previous token.
      # @rbs () -> Array[Integer]
      def data
        document = document_at(@path)
        return [] unless document

        classifier = TokenClassifier.new(document)
        encode(document.cst.segments, classifier.kinds(classifier.rule_names + other_rule_names))
      end

      private

      # @rbs (String path) -> Frontend::SourceDocument?
      def document_at(path)
        @store.snapshot_for(path)&.fetch(:document)
      end

      # @rbs () -> Array[String]
      def other_rule_names
        documents = (@store.files_for(@path) - [@path]).filter_map { |file| document_at(file) }
        documents.flat_map { |document| TokenClassifier.new(document).rule_names }
      end

      # The segments cover the whole source, so their texts give the position of each token.
      # @rbs (Array[Frontend::Segment] segments, Array[TokenClassifier::token_kind?] kinds) -> Array[Integer]
      def encode(segments, kinds)
        line_delta = 0
        start_delta = 0
        segments.flat_map do |segment|
          index = segment.token_index
          type, declared = SEGMENTS[segment.kind] || (index && kinds[index])
          segment.text.each_line.flat_map do |text|
            length = utf16_length(text.chomp)
            entry = [] #: Array[Integer]
            if type && length.positive?
              entry = [line_delta, start_delta, length, TYPES.index(type).to_i, declared ? 1 : 0]
              line_delta = start_delta = 0
            end
            if text.end_with?("\n")
              line_delta += 1
              start_delta = 0
            else
              start_delta += length
            end
            entry
          end
        end
      end

      # @rbs (String text) -> Integer
      def utf16_length(text)
        text.encode(Encoding::UTF_16LE).bytesize / 2
      end
    end
  end
end
