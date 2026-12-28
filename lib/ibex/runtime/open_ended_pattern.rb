# frozen_string_literal: true
# rbs_inline: enabled

require "strscan"

module Ibex
  module Runtime
    # Rewrites lexer patterns to tell whether text after the end of the buffer could change a match.
    # Each part of a pattern also matches the end of the buffer, so a match that needs more text extends to the end.
    class OpenEndedPattern
      COMMENT = /\(\?#[^)]*\)/ #: Regexp
      EXTENDED_COMMENT = /\s+|#[^\n]*|#{COMMENT}/ #: Regexp
      QUANTIFIER = /[*+?]|\{\d+(?:,\d*)?\}|\{,\d+\}/ #: Regexp
      GROUP = /\((?!\?)|\(\?(?:>|<[^\W\d]\w*>|(?<on>[mx]*)(?:-(?<off>[mix]*))?:)/ #: Regexp
      LOOKAHEAD = /\(\?[=!]/ #: Regexp
      LOOKBEHIND = /\(\?<[=!]/ #: Regexp
      ABSENT_TEXT = /\(\?~(?:\\[^\w]|[^\\()\[\]|*+?{.^$\s#])*\)/ #: Regexp
      ESCAPE = /\\(?:[pP]\{[^}]*\}|u(?:\h{4}|\{\h+\})|x\h{1,2}|0[0-7]{0,2}|c\w|[^\W\dcgkpuxCGKMPZ]|[^\w])/ #: Regexp
      CHARACTER = /#{ESCAPE}|[^\\()\[*+?|]/ #: Regexp

      # Return a pattern that matches if more text could change the match of one of these patterns.
      # Return nil if one of them cannot be rewritten, such as a pattern with a back-reference.
      # @rbs (Array[Regexp] patterns) -> Regexp?
      def self.compile(patterns)
        ignore_case = patterns.any?(&:casefold?)
        return if ignore_case && !patterns.all? { |pattern| pattern.source.ascii_only? }

        sources = catch(:unsupported) do
          patterns.map { |pattern| "(?>#{Regexp.new(new(pattern).source, pattern.options)})\\z" }
        end
        Regexp.new(sources.join("|"), ignore_case ? Regexp::IGNORECASE : 0) if sources
      rescue RegexpError
        nil
      end

      # @rbs (Regexp pattern) -> void
      def initialize(pattern)
        @scanner = StringScanner.new(pattern.source)
        @extended = pattern.options.anybits?(Regexp::EXTENDED)
      end

      # @rbs () -> String
      def source
        result = alternatives(@extended)
        @scanner.eos? ? result : unsupported
      end

      private

      # @rbs (bool extended) -> String
      def alternatives(extended)
        result = +""
        until @scanner.eos? || @scanner.check(/\)/)
          next if @scanner.skip(extended ? EXTENDED_COMMENT : COMMENT)

          result << (@scanner.scan("|") || part(extended))
        end
        result
      end

      # @rbs (bool extended) -> String
      def part(extended)
        "#{atom(extended)}#{@scanner.scan(/(?:#{QUANTIFIER}|#{extended ? EXTENDED_COMMENT : COMMENT})+/)}"
      end

      # @rbs (bool extended) -> String
      def atom(extended)
        start = @scanner.pos
        if @scanner.skip(LOOKAHEAD)
          ahead = group(extended)
          "(?:(?=(?:#{ahead})\\z)(?m:.*)|#{text_from(start)})"
        elsif @scanner.skip(LOOKBEHIND)
          group(extended)
          "(?:#{text_from(start)}|\\z)"
        elsif (header = @scanner.scan(GROUP))
          "#{header}#{group(extended_group?(extended))})"
        elsif @scanner.skip(/\\Z/)
          "(?:(?=\\n?\\z)(?m:.*))"
        else
          "(?:#{@scanner.scan(CHARACTER) || @scanner.scan(ABSENT_TEXT) || character_class}|\\z)"
        end
      end

      # @rbs (bool extended) -> bool
      def extended_group?(extended)
        return true if @scanner[:on].to_s.include?("x")

        extended && !@scanner[:off].to_s.include?("x")
      end

      # @rbs (bool extended) -> String
      def group(extended)
        result = alternatives(extended)
        @scanner.skip(/\)/) ? result : unsupported
      end

      # @rbs () -> String
      def character_class
        unsupported unless @scanner.check(/\[/)

        start = @scanner.pos
        depth = 0
        loop do
          case @scanner.scan(/\\.|[^\\]/m)
          when "[" then depth += 1
          when "]" then depth -= 1
          when nil then unsupported
          end
          return text_from(start) if depth.zero?
        end
      end

      # @rbs (Integer start) -> String
      def text_from(start) = @scanner.string.byteslice(start...@scanner.pos).to_s

      # @rbs () -> bot
      def unsupported = throw(:unsupported)
    end
  end
end
