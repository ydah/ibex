# frozen_string_literal: true

module Ibex
  module LSP
    # Lists the terminals and rules of one document for the symbol index.
    module DocumentOutline
      # LSP `SymbolKind` values for a function and a constant.
      SYMBOL_KINDS = { rule: 12, terminal: 14 }.freeze #: Hash[Symbol, Integer]

      # @rbs (String path) -> Array[lsp_object]
      def document_symbols(path)
        # @type self: SymbolIndex
        document = @documents[path]
        return [] unless document

        definitions = @occurrences.select do |entry|
          entry.path == path && entry.role == :definition && SYMBOL_KINDS.key?(entry.kind)
        end
        spans = rule_spans(document, definitions)
        codec = PositionCodec.new(document.source)
        definitions.sort_by { |entry| entry.span.start_byte }.map do |entry|
          outline_symbol(entry, codec, spans.fetch(entry.span.start_byte, entry.span))
        end
      end

      private

      # @rbs (SymbolOccurrence entry, PositionCodec codec, Frontend::SourceSpan span) -> lsp_object
      def outline_symbol(entry, codec, span)
        symbol = {
          "name" => entry.name, "kind" => SYMBOL_KINDS.fetch(entry.kind),
          "range" => codec.range(span), "selectionRange" => codec.range(entry.span)
        } #: lsp_object
        detail = entry.data[:signature] || entry.data[:display]
        symbol["detail"] = detail if detail.is_a?(String) && detail != entry.name
        symbol
      end

      # Map the start of each rule name to the span from the name to the last token of the rule.
      # The first entry covers the declarations before the rules.
      # @rbs (Frontend::SourceDocument document, Array[SymbolOccurrence] definitions) ->
      #   Hash[Integer, Frontend::SourceSpan]
      def rule_spans(document, definitions)
        starts = definitions.select { |entry| entry.kind == :rule }.to_h { |entry| [entry.span.start_byte, true] }
        grammar = document.tokens.reject { |token| %i[user_code eof inline].include?(token.type) }
        spans = grammar[0...-1].to_a.filter_map(&:span)
        spans.slice_when { |_left, right| starts.key?(right.start_byte) }.to_h do |rule|
          span = Frontend::SourceSpan.new(
            file: document.file, start: rule.fetch(0).start, finish: rule.fetch(-1).finish
          )
          [span.start_byte, span]
        end
      end
    end
  end
end
