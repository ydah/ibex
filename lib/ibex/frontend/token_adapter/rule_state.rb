# frozen_string_literal: true

module Ibex
  module Frontend
    class TokenAdapter
      # Classifies context-dependent tokens in the grammar rule section.
      class RuleState
        SCALAR_TYPES = {
          literal: :LITERAL, integer: :INTEGER, action: :ACTION, user_code: :USER_CODE
        }.freeze #: Hash[Symbol, external_token]

        attr_reader :section #: parser_section
        attr_reader :state #: Symbol

        # @rbs @delimiters: DelimiterTracker
        # @rbs @lhs_column: Integer?
        # @rbs @inline_column: Integer?
        # @rbs @rule_seen: bool?
        # @rbs @node_annotation: bool?

        # @rbs @extended: bool
        # @rbs @after_name_colon: bool?

        # @rbs (?extended: bool) -> void
        def initialize(extended: true)
          @extended = extended
          @state = :rules_lhs
          @section = :rules
          @delimiters = DelimiterTracker.new
        end

        # @rbs (Token token, Array[Token] remaining, last_external: external_token?) -> external_token
        def classify(token, remaining, last_external:)
          named = @after_name_colon
          @after_name_colon = @state == :rule_rhs && token.type == :":"
          external = if token.type == :identifier
                       classify_identifier(token, remaining, named)
                     elsif token.type == :node
                       @node_annotation = true
                       :NODE
                     elsif token.type == :inline
                       classify_inline(token)
                     elsif token.type == :empty
                       :EMPTY
                     elsif SCALAR_TYPES.key?(token.type)
                       SCALAR_TYPES.fetch(token.type)
                     else
                       classify_punctuation(token)
                     end
          @delimiters.observe(token, external, last_external)
          @node_annotation = false if token.type == :")" && @node_annotation
          external
        end

        # @rbs () -> Token?
        def group_opening
          @delimiters.group_opening
        end

        # @rbs () -> delimiter_kind?
        def open_delimiter_kind
          @delimiters.open_kind
        end

        # The name before the last colon, if it looks like a new rule but names a value.
        # @rbs (Array[Token] tokens) -> Token?
        def indented_name(tokens)
          lhs_column = @lhs_column
          return if lhs_column.nil? || tokens.length < 4 || tokens.fetch(-2).type != :":"
          return if @delimiters.open_kind && tokens.fetch(-1).type != :"("

          name = tokens.fetch(-3)
          name if name.type == :identifier && name.location.column > lhs_column &&
                  name.location.line > tokens.fetch(-4).location.line
        end

        # @rbs (Token? token) -> String?
        def expectation(token)
          return user_code_expectation(token) if @section == :user_code

          if @state == :rules_lhs && @section == :rules
            rules_lhs_expectation(token)
          elsif @state == :rule_colon
            ":"
          elsif @state == :rule_rhs && %w[) ,].include?(token&.value)
            "a grammar symbol"
          end
        end

        private

        # @rbs (Token? token) -> String
        def user_code_expectation(token)
          !@rule_seen && token&.value == "end" ? "at least one rule" : "eof"
        end

        # @rbs (Token token) -> external_token
        def classify_inline(token)
          @inline_column = token.location.column
          reset_rule_boundary if @state == :rule_rhs && @delimiters.empty?
          :INLINE
        end

        # @rbs (Token token, Array[Token] remaining, bool? named) -> external_token
        def classify_identifier(token, remaining, named)
          return :IDENTIFIER if @node_annotation
          return rule_lhs(token) if @state == :rules_lhs
          return :IDENTIFIER unless @state == :rule_rhs
          return :IDENTIFIER if named

          classify_rhs_identifier(token, remaining)
        end

        # @rbs (Token token, Array[Token] remaining) -> external_token
        def classify_rhs_identifier(token, remaining)
          value = string_value(token)
          return finish_rules if value == "end" && !@delimiters.open_kind

          following = remaining.first
          return :IDENTIFIER unless following
          return start_rule(token) if rule_boundary?(token, remaining) ||
                                      parameterized_rule_boundary?(token, remaining)
          return separated_terminal(token) if separated_list_call?(token, following)
          return :PARAMETERIZED_REFERENCE if parameterized_call?(token, following)

          :IDENTIFIER
        end

        # @rbs (Token token) -> external_token
        def rule_lhs(token)
          if string_value(token) == "end"
            @section = :user_code
            return :END
          end

          @rule_seen = true
          @lhs_column = [@inline_column, token.location.column].compact.min
          @inline_column = nil
          @state = :rule_colon
          :LHS
        end

        # @rbs (Token token, Array[Token] remaining) -> bool
        def rule_boundary?(token, remaining)
          lhs_column = @lhs_column
          colon = remaining.first
          return false unless lhs_column && @delimiters.empty? && colon&.type == :":"
          return true if token.location.column <= lhs_column

          !@extended && !RuleBoundary.named_reference?(token, colon, remaining[1])
        end

        # @rbs (Token token, Array[Token] remaining) -> bool
        def parameterized_rule_boundary?(token, remaining)
          lhs_column = @lhs_column
          opening = remaining.first
          return false unless lhs_column && @delimiters.empty? && token.location.column <= lhs_column
          return false unless opening&.type == :"(" && RuleBoundary.adjacent?(token, opening)

          parameter_definition_tail?(remaining.drop(1))
        end

        # @rbs (Array[Token] tail) -> bool
        def parameter_definition_tail?(tail)
          closing = tail.index { |entry| entry.type == :")" }
          return false unless closing && tail[closing + 1]&.type == :":"

          formals = tail.take(closing)
          !formals.empty? && formals.length.odd? &&
            formals.each_with_index.all? { |entry, index| entry.type == (index.even? ? :identifier : :",") }
        end

        # @rbs (Token token) -> external_token
        def start_rule(token)
          @rule_seen = true
          @lhs_column = token.location.column
          @state = :rule_colon
          :LHS
        end

        # @rbs () -> external_token
        def finish_rules
          @section = :user_code
          :END
        end

        # @rbs (Token token, Token following) -> bool
        def separated_list_call?(token, following)
          %w[separated_list separated_nonempty_list].include?(string_value(token)) && following.type == :"("
        end

        # @rbs (Token token) -> external_token
        def separated_terminal(token)
          string_value(token) == "separated_list" ? :SEPARATED_LIST : :SEPARATED_NONEMPTY_LIST
        end

        # @rbs (Token token, Token following) -> bool
        def parameterized_call?(token, following)
          following.type == :"(" && RuleBoundary.adjacent?(token, following)
        end

        # @rbs (Token token) -> external_token
        def classify_punctuation(token)
          @state = :rule_rhs if @state == :rule_colon && token.type == :":"
          reset_rule_boundary if @state == :rule_rhs && token.type == :";" && @delimiters.empty?
          string_value(token)
        end

        # @rbs () -> void
        def reset_rule_boundary
          @lhs_column = nil
          @state = :rules_lhs
        end

        # @rbs (Token? token) -> String
        def rules_lhs_expectation(token)
          return "identifier" unless token&.type == :eof

          @rule_seen ? "end" : "at least one rule"
        end

        # @rbs (Token token) -> String
        def string_value(token)
          value = token.value
          return value if value.is_a?(String)

          raise Ibex::Error, "#{token.location}: expected text token"
        end
      end
    end
  end
end
