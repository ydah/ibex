# frozen_string_literal: true

module Ibex
  module IR
    # Builds the expression that a generated lexer matches at the current position.
    module LexerPattern
      # @rbs (String pattern, String options) -> Regexp
      def self.regexp(pattern, options)
        flags = 0
        flags |= Regexp::IGNORECASE if options.include?("i")
        flags |= Regexp::MULTILINE if options.include?("m")
        flags |= Regexp::EXTENDED if options.include?("x")
        Regexp.new(pattern, flags) # rejects a pattern that is only valid inside the group
        # The line end keeps a trailing comment from hiding the closing parenthesis.
        closing = options.include?("x") && pattern.include?("#") ? "\n)" : ")"
        Regexp.new("\\A(?:#{pattern}#{closing}", flags)
      end
    end
  end
end
