# frozen_string_literal: true

module Ibex
  module Frontend
    # Parses productions and extended RHS items.
    module BootstrapParserRules
      EXTENDED_SUFFIXES = {
        "?": AST::Optional, "*": AST::Star, "+": AST::Plus
      }.freeze #: Hash[Symbol, singleton(AST::Optional) | singleton(AST::Star) | singleton(AST::Plus)]

      private

      # @rbs () -> Array[AST::Rule]
      def parse_rules
        # @type self: BootstrapParser
        rules = [] #: Array[AST::Rule]
        rules << parse_rule until keyword?("end") || %i[eof user_code].include?(current.type)
        fail_expected("at least one rule") if rules.empty?
        rules
      end

      # @rbs () -> AST::Rule
      def parse_rule
        # @type self: BootstrapParser
        inline = accept(:inline)
        extended_only!(inline.location, "inline rules") if inline
        lhs = expect(:identifier)
        parameters = parse_rule_parameters(lhs)
        expect(:":")
        alternatives = [] #: Array[AST::Alternative]
        loop do
          alternatives << parse_alternative([(inline || lhs).location.column, lhs.location.column].min)
          next if accept(:|)

          accept(:";")
          break
        end
        AST::Rule.new(
          lhs: token_string(lhs), parameters: parameters, alternatives: alternatives, loc: lhs.location,
          inline: !!inline
        )
      end

      # @rbs (Integer rule_column) -> AST::Alternative
      def parse_alternative(rule_column)
        # @type self: BootstrapParser
        location = current.location
        items = [] #: Array[AST::item]
        precedence = nil #: String?
        until alternative_end?(rule_column)
          if precedence.nil? && accept(:"=")
            precedence = parse_symbol_name
          else
            items << parse_item
          end
        end
        action = nil #: AST::InlineAction?
        last_item = items.last
        if last_item.is_a?(AST::InlineAction)
          items.pop
          action = last_item
        end
        node_annotation = parse_node_annotation
        AST::Alternative.new(
          items: items, action: action, precedence: precedence, node_annotation: node_annotation, loc: location
        )
      end

      # @rbs () -> AST::NodeAnnotation?
      def parse_node_annotation
        # @type self: BootstrapParser
        marker = accept(:node)
        return unless marker

        extended_only!(marker.location, "@node")
        name = expect(:identifier)
        expect(:"(")
        fields = [] #: Array[String]
        unless current.type == :")"
          fields << token_string(expect(:identifier))
          fields << token_string(expect(:identifier)) while accept(:",")
        end
        expect(:")")
        AST::NodeAnnotation.new(name: token_string(name), fields: fields, loc: marker.location)
      end

      # @rbs () -> AST::item
      def parse_item
        # @type self: BootstrapParser
        return parse_action if current.type == :action

        if current.type == :empty
          token = advance
          extended_only!(token.location, "%empty")
          return AST::Empty.new(loc: token.location)
        end
        return parse_separated_list if separated_list?
        return parse_parameterized_reference if parameterized_call?
        return parse_group if current.type == :"("

        token = expect_symbol
        named_reference, suffixes = parse_item_tail
        item = AST::SymbolReference.new(name: token_string(token), named_reference: named_reference,
                                        loc: token.location)
        apply_suffixes(item, suffixes)
      end

      # @rbs () -> AST::InlineAction
      def parse_action
        # @type self: BootstrapParser
        token = advance
        AST::InlineAction.new(code: token_string(token), loc: token.location)
      end

      # @rbs () -> String?
      def parse_named_reference
        # @type self: BootstrapParser
        return nil unless current.type == :":"

        extended_only!(current.location, "named references")
        advance
        token_string(expect(:identifier))
      end

      # @rbs () -> [String?, Array[Token]]
      def parse_item_tail
        # @type self: BootstrapParser
        suffixes = parse_suffixes
        [parse_named_reference, suffixes + parse_suffixes]
      end

      # @rbs () -> Array[Token]
      def parse_suffixes
        # @type self: BootstrapParser
        extended_only!(current.location, "EBNF suffixes") if EXTENDED_SUFFIXES.key?(current.type)
        suffixes = [] #: Array[Token]
        suffixes << advance while EXTENDED_SUFFIXES.key?(current.type)
        suffixes
      end

      # @rbs (AST::item item, Array[Token] suffixes) -> AST::item
      def apply_suffixes(item, suffixes)
        suffixes.reduce(item) do |wrapped, suffix|
          EXTENDED_SUFFIXES.fetch(suffix.type).new(item: wrapped, loc: suffix.location)
        end
      end

      # @rbs () -> AST::item
      def parse_group
        # @type self: BootstrapParser
        opening = advance
        extended_only!(opening.location, "EBNF groups")
        alternatives = [[]] #: Array[Array[AST::item]]
        until current.type == :")"
          fail_at(opening.location, "unterminated EBNF group") if current.type == :eof
          if accept(:|)
            alternatives << []
            next
          end
          fail_at(current.location, "actions inside EBNF groups are not supported") if current.type == :action

          alternatives.last << parse_item
        end
        expect(:")")
        named_reference, suffixes = parse_item_tail
        group = AST::Group.new(alternatives: alternatives, named_reference: named_reference, loc: opening.location)
        apply_suffixes(group, suffixes)
      end

      # @rbs () -> AST::SeparatedList
      def parse_separated_list
        # @type self: BootstrapParser
        function = advance
        extended_only!(function.location, "separated lists")
        expect(:"(")
        item = parse_item
        expect(:",")
        separator = parse_item
        expect(:")")
        AST::SeparatedList.new(item: item, separator: separator,
                               nonempty: function.value == "separated_nonempty_list",
                               named_reference: parse_named_reference, loc: function.location)
      end

      # @rbs (Integer rule_column) -> bool
      def alternative_end?(rule_column)
        # @type self: BootstrapParser
        %i[| ; inline node eof user_code].include?(current.type) || keyword?("end") || rule_start?(rule_column)
      end

      # @rbs (Integer rule_column) -> bool
      def rule_start?(rule_column)
        # @type self: BootstrapParser
        return false unless current.type == :identifier

        definition = lookahead.type == :":"
        if current.location.column > rule_column
          return definition && @mode == :default &&
                 !RuleBoundary.named_reference?(current, lookahead, @tokens[@index + 2])
        end

        definition || parameterized_rule_start?
      end

      # @rbs () -> bool
      def separated_list?
        # @type self: BootstrapParser
        %w[separated_list separated_nonempty_list].include?(current.value) && lookahead.type == :"("
      end
    end
  end
end
