# frozen_string_literal: true

module Ibex
  module LSP
    # Locates lossless frontend tokens used by the symbol index.
    module SymbolIndexSourceQueries
      private

      # @rbs (Frontend::SourceDocument document, Frontend::Location start,
      #   Frontend::Location? finish) -> Array[Frontend::Token]
      def tokens_between(document, start, finish)
        finish_index = finish ? token_index(document, finish) : document.tokens.length
        document.tokens[token_index(document, start)...finish_index] || []
      end

      # The index of the first token at or after the location. The tokens are in source order.
      # @rbs (Frontend::SourceDocument document, Frontend::Location location) -> Integer
      def token_index(document, location)
        document.tokens.bsearch_index { |token| !location_before?(token.location, location) } || document.tokens.length
      end

      # @rbs (Frontend::SourceDocument document, Frontend::Location location, String value) -> Frontend::Token?
      def token_at(document, location, value)
        positions = token_positions(document)
        token = positions[[location.line, location.column]]
        token if token && token.value == value
      end

      # @rbs (Frontend::SourceDocument document) -> Hash[[Integer, Integer], Frontend::Token]
      def token_positions(document)
        empty = {} #: Hash[Frontend::SourceDocument, Hash[[Integer, Integer], Frontend::Token]]
        @token_positions ||= empty.compare_by_identity
        @token_positions[document] ||= document.tokens.reverse.to_h do |token|
          [[token.location.line, token.location.column], token]
        end
      end

      # @rbs (Frontend::SourceDocument document, Frontend::Token lhs_token) -> Array[Frontend::Token]
      def parameter_tokens(document, lhs_token)
        tail = tokens_between(document, lhs_token.location, nil).drop(1)
        return [] unless tail.first&.type == :"("

        tail.take_while { |token| token.type != :")" }.select { |token| token.type == :identifier }
      end

      # @rbs (String name, Array[String] parameters, bool inline) -> String
      def rule_signature(name, parameters, inline)
        formals = "(#{parameters.join(', ')})" unless parameters.empty?
        "#{'%inline ' if inline}#{name}#{formals}"
      end

      # @rbs (Frontend::AST::declaration declaration) -> Array[String]
      def declaration_reference_names(declaration)
        case declaration
        when Frontend::AST::Start, Frontend::AST::OnErrorReduce
          declaration.names
        when Frontend::AST::Recovery
          declaration.sync_tokens
        when Frontend::AST::DisplayName, Frontend::AST::SemanticType, Frontend::AST::Printer
          [declaration.name]
        when Frontend::AST::Convert
          declaration.pairs.map(&:name)
        when Frontend::AST::Precedence
          declaration.levels.flat_map(&:symbols)
        else
          []
        end
      end

      # @rbs (Frontend::Location left, Frontend::Location right) -> bool
      def location_before?(left, right)
        left.line < right.line || (left.line == right.line && left.column < right.column)
      end
    end
  end
end
