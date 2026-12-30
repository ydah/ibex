# frozen_string_literal: true

module Ibex
  module LSP
    # Indexes the terminals that lexer rules name and that their actions emit.
    module SymbolIndexLexerReferences
      EMITTED_TERMINAL = /\bemit[\s(]\s*:([A-Za-z_][A-Za-z0-9_]*)/ #: Regexp

      private

      # The first lexer rule of a terminal defines it, unless a token declaration does.
      # @rbs (String path, Frontend::SourceDocument document) -> void
      def collect_lexer_definitions(path, document)
        # @type self: SymbolIndexBuilder
        return unless document.tokens.any? { |token| token.value == "lexer" }

        TokenClassifier.new(document).lexer_names.each do |token|
          name = token.value.to_s
          span = token.span
          next if span.nil? || @global_kinds.key?(name)

          add_named_tokens(path, [token], [name], :terminal, :definition)
          @lexer_definitions[[path, span.start_byte]] = true
        end
      end

      # @rbs (String path, Frontend::SourceDocument document, Frontend::AST::declaration lexer,
      #   Frontend::Location? following) -> void
      def collect_lexer_references(path, document, lexer, following)
        # @type self: SymbolIndexBuilder
        return unless lexer.is_a?(Frontend::AST::Lexer)

        collect_lexer_rules(path, document, lexer.definitions)
        tokens_between(document, lexer.loc, following).each do |token|
          collect_emitted_terminals(path, document, token) if token.type == :action
        end
      end

      # @rbs (String path, Frontend::SourceDocument document, Array[Frontend::AST::lexer_entry] definitions) -> void
      def collect_lexer_rules(path, document, definitions)
        # @type self: SymbolIndexBuilder
        definitions.each do |definition|
          if definition.is_a?(Frontend::AST::LexerState)
            collect_lexer_rules(path, document, definition.definitions)
          elsif (name = definition.token)
            token = token_at(document, definition.loc, name)
            add_global_reference(path, token.span, name) if token
          end
        end
      end

      # @rbs (String path, Frontend::SourceDocument document, Frontend::Token token) -> void
      def collect_emitted_terminals(path, document, token)
        # @type self: SymbolIndexBuilder
        span = token.span
        return unless span

        code = document.slice(span)
        code.to_enum(:scan, EMITTED_TERMINAL).each do
          match = Regexp.last_match || raise("emitted terminal match is missing")
          name = match[1] || raise("emitted terminal name is missing")
          next unless @global_kinds[name] == :terminal

          start = span.start_byte + (code[0...match.begin(1)] || "").bytesize
          add_global_reference(path, document.span(start, start + name.bytesize), name)
        end
      end
    end
  end
end
