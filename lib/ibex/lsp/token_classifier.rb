# frozen_string_literal: true

module Ibex
  module LSP
    # Finds the meaning of each token without the AST, so that it also works in a grammar with a syntax error.
    class TokenClassifier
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

      # @rbs @tokens: Array[[external_token?, Frontend::Token]]
      # @rbs @rules: Hash[String, bool]
      # @rbs @parameters: Array[String]
      # @rbs @declaration: Symbol?
      # @rbs @previous: external_token?
      # @rbs @context: Symbol?

      # @rbs (Frontend::SourceDocument document) -> void
      def initialize(document)
        @tokens = classified_tokens(document)
        @rules = {}
        @parameters = []
      end

      # The names of the rules that this document defines.
      # @rbs () -> Array[String]
      def rule_names
        @tokens.filter_map { |external, token| token.value.to_s if external == :LHS }
      end

      # The terminals that lexer rules name.
      # @rbs () -> Array[Frontend::Token]
      def lexer_names
        inside = false
        @tokens.each_cons(2).filter_map do |(previous, _), (external, token)|
          section = external.is_a?(Symbol) && !(NAMES + LEXER_WORDS + SCALARS.keys).include?(external)
          inside = external == :LEXER if section
          token if inside && external == :IDENTIFIER && previous != :STATE
        end
      end

      # The LSP token type of each token, and whether the token declares the name.
      # @rbs (Array[String] rules) -> Array[token_kind?]
      def kinds(rules)
        @rules = rules.to_h { |name| [name, true] }
        @declaration = @previous = @context = nil
        @tokens.map { |external, token| token_kind(external, token).tap { @previous = external } }
      end

      private

      # The parser's own classification. A token that the parser cannot classify has no color.
      # @rbs (Frontend::SourceDocument document) ->
      #   Array[[external_token?, Frontend::Token]]
      def classified_tokens(document)
        fragment = document.tokens.first&.value == "fragment"
        extended = fragment || (!document.ast.nil? && WorkspaceAnalyzer.mode(document) == :extended)
        adapter = Frontend::TokenAdapter.new(document.tokens, extended: extended)
        externals = document.tokens.map do |token|
          external, = adapter.next_token || nil
          [external, token]
        rescue Ibex::Error
          [nil, token]
        end #: Array[[external_token?, Frontend::Token]]
        after_open_groups(externals)
      end

      # The parser reads everything after an open parenthesis as its group. A line that starts a rule ends the group.
      # @rbs (Array[[external_token?, Frontend::Token]] tokens) -> Array[[external_token?, Frontend::Token]]
      def after_open_groups(tokens)
        first = tokens.index { |external, _| external == :LHS }
        return tokens unless first

        column = tokens.fetch(first).last.location.column
        tokens.each_with_index.map do |(external, token), index|
          next [external, token] unless index > first && NAMES.include?(external)

          inline = tokens.fetch(index - 1).first == :INLINE
          next [external, token] unless inline || token.location.column <= column
          next [:END, token] if token.value == "end"

          [inline || rule_start?(tokens, index) ? :LHS : external, token]
        end
      end

      # @rbs (Array[[external_token?, Frontend::Token]] tokens, Integer index) -> bool
      def rule_start?(tokens, index)
        return false if tokens.fetch(index - 1).last.location.line == tokens.fetch(index).last.location.line

        following = index + 1
        if tokens[following]&.first == "("
          following += 1 while [:IDENTIFIER, "(", ","].include?(tokens[following]&.first)
          following += 1 if tokens[following]&.first == ")"
        end
        tokens[following]&.first == ":"
      end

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

        symbol_kind(name, @declaration == :TOKEN)
      end

      # @rbs (String name, bool declared) -> token_kind
      def symbol_kind(name, declared)
        @rules.key?(name) ? ["function", false] : ["enumMember", declared]
      end
    end
  end
end
