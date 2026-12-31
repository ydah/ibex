# frozen_string_literal: true

module Ibex
  module LSP
    # Completes the names that the grammar gives to an action: terminals, lexer states, and values.
    class ActionCompletion
      TERMINAL = /\bemit[\s(]\s*:\w*\z/ #: Regexp
      STATE = /\b(?:push_state(?:\s*\(\s*|\s+)|lexer_state\s*[=!]?=\s*):\w*\z/ #: Regexp

      # @rbs (Frontend::SourceDocument document, Integer offset) -> void
      def initialize(document, offset)
        @document = document
        @token = document.tokens.find do |token|
          span = token.span
          token.type == :action && span && span.start_byte < offset && offset < span.end_byte
        end #: Frontend::Token?
        start = @token&.span&.start_byte
        @code = start ? document.source.byteslice(start + 1, offset - start - 1).to_s : "" #: String
      end

      # @rbs () -> bool
      def action? = !@token.nil?

      # @rbs () -> bool
      def terminal? = @code.match?(TERMINAL)

      # @rbs (Array[Frontend::SourceDocument] documents) -> Array[String]
      def states(documents)
        return [] unless @code.match?(STATE)

        ["INITIAL"] + documents.flat_map do |document|
          document.tokens.each_cons(3).filter_map do |keyword, name, opening|
            name&.value.to_s if keyword&.value == "state" && opening&.value == "do"
          end
        end
      end

      # The names of the values that the action can read, if the cursor follows the start of a local variable.
      # @rbs () -> Array[String]
      def values
        ast = @document.ast
        token = @token
        span = token&.span
        return [] unless ast && token && span && variable?(span)

        _rule, items = ActionValueHover.values_before(ast, token.location)
        items.filter_map { |item| SymbolIndexNamedReferences.value_name(item) }
      end

      private

      # @rbs (Frontend::SourceSpan span) -> bool
      def variable?(span)
        code = @document.slice(span)[1..].to_s.delete_suffix("}")
        SymbolIndexNamedReferences.identifiers(code, []).any? do |name, offset|
          offset < @code.bytesize && @code.bytesize <= offset + name.bytesize
        end
      end
    end
  end
end
