# frozen_string_literal: true

module Ibex
  module Frontend
    # Separates compatible rule definitions from the tightly written `symbol:name` reference form.
    module RuleBoundary
      # @rbs (Token symbol, Token colon, ?Token? name) -> bool
      def self.named_reference?(symbol, colon, name = nil)
        return false unless name && name.type == :identifier

        adjacent?(symbol, colon) && adjacent?(colon, name)
      end

      # @rbs (Token left, Token right) -> bool
      def self.adjacent?(left, right)
        left_span = left.span
        right_span = right.span
        return left_span.end_byte == right_span.start_byte if left_span && right_span

        left.location.line == right.location.line &&
          left.location.column + left.value.to_s.length == right.location.column
      end
    end
  end
end
