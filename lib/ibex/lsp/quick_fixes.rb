# frozen_string_literal: true

module Ibex
  module LSP
    # Offers to replace a misspelled name when the message of a diagnostic suggests a similar one.
    class QuickFixes
      SUGGESTION = /([A-Za-z_]\w*); did you mean `?([A-Za-z_]\w*)`?\?\z/ #: Regexp

      # @rbs (DocumentStore store, String path) -> void
      def initialize(store, path)
        @store = store
        @path = path
      end

      # @rbs (Array[Object?] diagnostics) -> Array[lsp_object]
      def call(diagnostics)
        snapshot = @store.snapshot_for(@path)
        document = snapshot&.fetch(:document)
        return [] unless snapshot && document

        version = snapshot.fetch(:version) if snapshot.fetch(:open)
        diagnostics.filter_map { |diagnostic| fix(diagnostic, document, version) if diagnostic.is_a?(Hash) }
      end

      private

      # @rbs (Hash[untyped, untyped] diagnostic, Frontend::SourceDocument document, Integer? version) -> lsp_object?
      def fix(diagnostic, document, version)
        match = diagnostic["message"].to_s.match(SUGGESTION)
        return unless match

        codec = PositionCodec.new(document.source)
        span = misspelled(document, codec.byte_offset(diagnostic.dig("range", "start")), match[1])
        return unless span

        edit = { "range" => codec.range(span), "newText" => match[2] }
        {
          "title" => "Change to `#{match[2]}`", "kind" => "quickfix", "isPreferred" => true,
          "diagnostics" => [diagnostic],
          "edit" => { "documentChanges" => [
            { "textDocument" => { "uri" => @store.uri_for(@path), "version" => version }, "edits" => [edit] }
          ] }
        }
      rescue ArgumentError
        nil # The document changed after the diagnostic.
      end

      # Some errors start at the declaration or the alternative that has the name.
      # @rbs (Frontend::SourceDocument document, Integer offset, String? name) -> Frontend::SourceSpan?
      def misspelled(document, offset, name)
        document.tokens.each do |token|
          span = token.span
          return span if span && span.start_byte >= offset && token.type == :identifier && token.value == name
        end
        nil
      end
    end
  end
end
