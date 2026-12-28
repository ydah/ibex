# frozen_string_literal: true
# rbs_inline: enabled

require_relative "../frontend"

module Ibex
  class Fix
    # Edits a grammar at the places of its tokens, so comments and the layout do not matter.
    class SourceEdits
      ALTERNATIVE_ENDS = ["|", ";", :LHS, :INLINE, :NODE, :END].freeze #: Array[Frontend::external_token]
      private_constant :ALTERNATIVE_ENDS

      # @rbs @bytes: String
      # @rbs @tokens: Array[[Frontend::external_token, Frontend::Token]]

      # @rbs (String source, extended: bool) -> void
      def initialize(source, extended:)
        @bytes = source.b
        adapter = Frontend::TokenAdapter.new(Frontend::Lexer.new(source, file: "(fix)").tokenize, extended: extended)
        @tokens = []
        while (token = adapter.next_token)
          @tokens << token
        end
      end

      # @rbs (String lines) -> String
      def insert_before_rule(lines)
        index = find(:RULE) || raise(Ibex::Error, "(fix):1:1: source has no rule section")
        insert_lines(index, lines)
      end

      # Declare the number of conflicts, or change the number in the declaration.
      # @rbs (Integer count, reduce_reduce: bool) -> String
      def expect(count, reduce_reduce:)
        declaration = find(reduce_reduce ? :EXPECT_RR : :EXPECT)
        return replace(span(declaration + 1), count.to_s) if declaration

        insert_before_rule("#{reduce_reduce ? '%expect-rr' : 'expect'} #{count}\n")
      end

      # @rbs (String level) -> String
      def insert_lowest_level(level)
        lowest = find(:PRECLOW)
        return insert_before_rule("preclow\n#{level}prechigh\n") unless lowest

        highest = find(:PRECHIGH) || lowest
        insert_lines(highest < lowest ? lowest : lowest + 1, level)
      end

      # @rbs (Hash[Symbol, Object?] location, String text) -> String?
      def append_to_alternative(location, text)
        start = @tokens.index do |_type, token|
          [token.location.line, token.location.column] == location.values_at(:line, :column)
        end
        return unless start

        finish = alternative_end(start)
        position = span(finish - 1).last
        replace([position, position], " #{text}")
      end

      # @rbs (String nonterminal) -> String?
      def inline(nonterminal)
        index = @tokens.index { |type, token| type == :LHS && token.value == nonterminal }
        return unless index

        position = span(index).first
        replace([position, position], "%inline ")
      end

      private

      # @rbs (Frontend::external_token type) -> Integer?
      def find(type)
        @tokens.index { |candidate, _token| candidate == type }
      end

      # @rbs (Integer start) -> Integer
      def alternative_end(start)
        depth = 0
        (start...@tokens.length).each do |index|
          type = @tokens.fetch(index).first
          return index if depth.zero? && ALTERNATIVE_ENDS.include?(type)

          depth += 1 if type == "("
          depth -= 1 if type == ")"
        end
        @tokens.length
      end

      # @rbs (Integer index) -> [Integer, Integer]
      def span(index)
        span = @tokens.fetch(index).last.span || raise(Ibex::Error, "(fix):1:1: source token has no position")
        [span.start_byte, span.end_byte]
      end

      # Put whole lines before a token, which keeps the rest of its line.
      # @rbs (Integer index, String lines) -> String
      def insert_lines(index, lines)
        position = span(index).first
        line_start = position.zero? ? 0 : (@bytes.rindex("\n", position - 1) || -1) + 1
        return replace([line_start, line_start], lines) if @bytes[line_start...position].to_s.strip.empty?

        replace([position, position], "\n#{lines}")
      end

      # @rbs ([Integer, Integer] range, String text) -> String
      def replace(range, text)
        start, finish = range
        "#{@bytes[0...start]}#{text.b}#{@bytes[finish..]}".force_encoding(Encoding::UTF_8)
      end
    end
  end
end
