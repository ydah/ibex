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
      SCALARS = { LITERAL: "string", REGEXP: "regexp", INTEGER: "number", ACTION: nil, USER_CODE: nil }
                .freeze #: Hash[Symbol, String?]
      NAMES = %i[IDENTIFIER PARAMETERIZED_REFERENCE LHS].freeze #: Array[Symbol]
      LEXER_WORDS = %i[STATE DO SKIP ON END].freeze #: Array[Symbol]
      SYMBOL_DECLARATIONS = %i[
        TOKEN LEFT RIGHT NONASSOC PRECEDENCE START CONVERT DISPLAY TYPE PRINTER RECOVER ON_ERROR_REDUCE LEXER
      ].freeze #: Array[Symbol]

      # @rbs!
      #   type external_token = Frontend::external_token
      #   type token_kind = [String?, bool]

      # @rbs @store: DocumentStore
      # @rbs @path: String
      # @rbs @rules: Hash[String, bool]
      # @rbs @parameters: Array[String]
      # @rbs @declaration: Symbol?
      # @rbs @previous: external_token?
      # @rbs @context: Symbol?

      # @rbs (DocumentStore store, String path) -> void
      def initialize(store, path)
        @store = store
        @path = path
        @rules = {}
        @parameters = []
      end

      # The LSP encoding: five integers for each token, with a position relative to the previous token.
      # @rbs () -> Array[Integer]
      def data
        document = document_at(@path)
        return [] unless document

        tokens = classified_tokens(document)
        collect_rules(tokens)
        kinds = tokens.map { |external, token| token_kind(external, token).tap { @previous = external } }
        encode(document.cst.segments, kinds)
      end

      private

      # @rbs (String path) -> Frontend::SourceDocument?
      def document_at(path)
        @store.snapshot_for(path)&.fetch(:document)
      end

      # @rbs (Array[[external_token?, Frontend::Token]] tokens) -> void
      def collect_rules(tokens)
        others = (@store.files_for(@path) - [@path]).filter_map { |file| document_at(file) }
        [tokens, *others.map { |document| classified_tokens(document) }].each do |entries|
          entries.each { |external, token| @rules[token.value.to_s] = true if external == :LHS }
        end
      end

      # The parser's own classification. A token that the parser cannot classify has no color.
      # @rbs (Frontend::SourceDocument document) ->
      #   Array[[external_token?, Frontend::Token]]
      def classified_tokens(document)
        fragment = document.tokens.first&.value == "fragment"
        extended = fragment || (!document.ast.nil? && WorkspaceAnalyzer.mode(document) == :extended)
        adapter = Frontend::TokenAdapter.new(document.tokens, extended: extended)
        document.tokens.map do |token|
          external, = adapter.next_token || nil
          [external, token]
        rescue Ibex::Error
          [nil, token]
        end
      end

      # The type and whether the token declares the name.
      # @rbs (external_token? external, Frontend::Token token) -> token_kind?
      def token_kind(external, token)
        if external.is_a?(String)
          observe_punctuation(external)
        elsif external && NAMES.include?(external)
          name_kind(external, token.value.to_s)
        elsif external && !SCALARS.key?(external)
          observe_keyword(external)
        elsif external
          [SCALARS[external], false]
        end
      end

      # @rbs (Symbol external) -> token_kind
      def observe_keyword(external)
        lexer_word = @declaration == :LEXER && LEXER_WORDS.include?(external)
        @declaration = external unless lexer_word || @declaration == :RULE
        @context = :node if external == :NODE
        ["keyword", false]
      end

      # The first colon after the name of a rule starts its body. Another colon precedes the name of a value.
      # @rbs (String external) -> nil
      def observe_punctuation(external)
        if external == ":"
          @context = @context == :rule_name ? nil : :value_name
        elsif external == ")" && @context == :node
          @context = nil
        end
        nil
      end

      # @rbs (Symbol external, String name) -> token_kind?
      def name_kind(external, name)
        return declaration_name_kind(name) unless @declaration == :RULE
        return start_rule if external == :LHS
        return if @context == :node

        if @context == :rule_name
          @parameters += [name]
          return ["parameter", true]
        end
        return ["variable", true] if @context == :value_name && @previous == ":"

        @parameters.include?(name) ? ["parameter", false] : symbol_kind(name, false)
      end

      # @rbs () -> token_kind
      def start_rule
        @context = :rule_name
        @parameters = []
        ["function", true]
      end

      # @rbs (String name) -> token_kind?
      def declaration_name_kind(name)
        return ["class", false] if @declaration == :CLASS
        return ["keyword", false] if @previous == :RECOVER
        return if @previous == :STATE || !SYMBOL_DECLARATIONS.include?(@declaration)

        symbol_kind(name, %i[TOKEN LEXER].include?(@declaration))
      end

      # @rbs (String name, bool declared) -> token_kind
      def symbol_kind(name, declared)
        @rules.key?(name) ? ["function", false] : ["enumMember", declared]
      end

      # The segments cover the whole source, so their texts give the position of each token.
      # @rbs (Array[Frontend::Segment] segments, Array[token_kind?] kinds) -> Array[Integer]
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
