# frozen_string_literal: true

module Ibex
  module LSP
    # Shows which symbol of the rule fills `val[N]` in an action.
    class ActionValueHover
      READ = /(?<![\w.@$])val\[\s*(-?\d+)\s*\]/ #: Regexp

      # The rule of an action and the items that fill `val` before it.
      # @rbs (Frontend::AST::Root | Frontend::AST::Fragment ast, Frontend::Location location) ->
      #   [Frontend::AST::Rule?, Array[Frontend::AST::item]]
      def self.values_before(ast, location)
        ast.rules.each do |rule|
          rule.alternatives.each do |alternative|
            items = alternative.items.grep_v(Frontend::AST::Empty)
            return [rule, items] if alternative.action&.loc == location

            index = items.index { |item| item.is_a?(Frontend::AST::InlineAction) && item.loc == location }
            return [rule, items.take(index)] if index
          end
        end
        [nil, []]
      end

      # @rbs (DocumentStore store, String path) -> void
      def initialize(store, path)
        @store = store
        @path = path
      end

      # @rbs (lsp_object position) -> lsp_object?
      def hover(position)
        document = @store.snapshot_for(@path)&.fetch(:document)
        ast = document&.ast
        return unless document && ast

        codec = PositionCodec.new(document.source)
        read, location, index = read_at(document, codec.byte_offset(position))
        return unless read && location && index

        text = value_text(document, ast, location, index)
        return unless text

        { "contents" => { "kind" => "markdown", "value" => "`#{document.slice(read)}` — #{text}" },
          "range" => codec.range(read) }
      end

      private

      # @rbs (Frontend::SourceDocument document, Frontend::AST::Root | Frontend::AST::Fragment ast,
      #   Frontend::Location location, Integer index) -> String?
      def value_text(document, ast, location, index)
        rule, values = ActionValueHover.values_before(ast, location)
        item = values[index]
        return unless rule && item

        place = index % values.length
        "#{item_text(document, item, values[place + 1])}, value #{place + 1} of #{values.length} in `#{rule.lhs}`"
      end

      # @rbs (Frontend::SourceSpan? span, Integer offset) -> bool
      def covers?(span, offset)
        !span.nil? && span.start_byte <= offset && offset < span.end_byte
      end

      # The read of `val` at the offset, the location of its action, and the index that it reads.
      # @rbs (Frontend::SourceDocument document, Integer offset) ->
      #   [Frontend::SourceSpan, Frontend::Location, Integer]?
      def read_at(document, offset)
        token = document.tokens.find { |entry| entry.type == :action && covers?(entry.span, offset) }
        span = token&.span
        return unless token && span

        code = document.slice(span)
        code.to_enum(:scan, READ).each do
          match = Regexp.last_match || raise("value read match is missing")
          start = span.start_byte + match.pre_match.bytesize
          read = document.span(start, start + match[0].to_s.bytesize)
          return [read, token.location, match[1].to_i] if covers?(read, offset)
        end
        nil
      end

      # The item as the grammar writes it.
      # @rbs (Frontend::SourceDocument document, Frontend::AST::item item, Frontend::AST::item? following) -> String
      def item_text(document, item, following)
        return "the result of the action in line #{item.loc.line}" if item.is_a?(Frontend::AST::InlineAction)

        finish = following && start_location(following)
        tokens = document.tokens.drop_while { |token| token.location != start_location(item) }
        tokens = tokens.take_while { |token| !%i[action =].include?(token.type) && token.location != finish }
        first = tokens.first&.span
        last = tokens.last&.span
        first && last ? "`#{document.slice(document.span(first.start_byte, last.end_byte))}`" : "a symbol"
      end

      # The location of `?`, `*`, and `+` is the location of the sign after the item.
      # @rbs (Frontend::AST::item item) -> Frontend::Location
      def start_location(item)
        case item
        when Frontend::AST::Optional, Frontend::AST::Star, Frontend::AST::Plus then start_location(item.item)
        else item.loc
        end
      end
    end
  end
end
