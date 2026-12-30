# frozen_string_literal: true

module Ibex
  module LSP
    # Lists the terminals, rules, and foldable lines of one document for the symbol index.
    module DocumentOutline
      # LSP `SymbolKind` values for a function and a constant.
      SYMBOL_KINDS = { rule: 12, terminal: 14 }.freeze #: Hash[Symbol, Integer]

      # @rbs (String path) -> Array[lsp_object]
      def document_symbols(path)
        # @type self: SymbolIndex
        document = @documents[path]
        return [] unless document

        definitions = outline_definitions(path, SYMBOL_KINDS.keys)
        spans = rule_spans(document, definitions)
        codec = PositionCodec.new(document.source)
        definitions.sort_by { |entry| entry.span.start_byte }.map do |entry|
          outline_symbol(entry, codec, spans.fetch(entry.span.start_byte, entry.span))
        end
      end

      # The rules, actions, block comments, and user code of several lines. The last line of an action stays visible.
      # @rbs (String path) -> Array[lsp_object]
      def folding_ranges(path)
        # @type self: SymbolIndex
        document = @documents[path]
        return [] unless document

        rules = outline_definitions(path, [:rule])
        spans = rule_spans(document, rules).slice(*rules.map { |entry| entry.span.start_byte }).values
        ranges = spans.map { |span| folding_range(span.start.line, span.finish.line) }
        ranges += document.cst.segments.filter_map { |segment| segment_folding_range(segment) }
        ranges.select { |range| range["startLine"] < range["endLine"] }
              .uniq { |range| range["startLine"] }.sort_by { |range| range["startLine"] }
      end

      private

      # @rbs (String path, Array[Symbol] kinds) -> Array[SymbolOccurrence]
      def outline_definitions(path, kinds)
        # @type self: SymbolIndex
        @occurrences.select { |entry| entry.path == path && entry.role == :definition && kinds.include?(entry.kind) }
      end

      # @rbs (Frontend::Segment segment) -> lsp_object?
      def segment_folding_range(segment)
        first = segment.span.start.line
        last = first + segment.text.rstrip.count("\n")
        case segment.kind
        when :action then folding_range(first, last - 1)
        when :user_code_body then folding_range(first - 1, last) unless segment.text.strip.empty?
        when :block_comment then folding_range(first, last).merge("kind" => "comment")
        end
      end

      # @rbs (Integer first, Integer last) -> lsp_object
      def folding_range(first, last)
        { "startLine" => first - 1, "endLine" => last - 1 }
      end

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
