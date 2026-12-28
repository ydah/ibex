# frozen_string_literal: true
# rbs_inline: enabled

module Ibex
  module Codegen
    # Rewrites semantic-location expressions without touching Ruby literals,
    # comments, heredoc bodies, or ordinary instance/class variables.
    class ActionLocations
      SEMANTIC_HELPERS = %w[loc result_loc].freeze #: Array[String]
      private_constant :SEMANTIC_HELPERS

      # @rbs @source: String
      # @rbs @maximum: Integer
      # @rbs @location: IR::location

      # @rbs (String source, maximum: Integer, location: IR::location) -> void
      def initialize(source, maximum:, location:)
        @source = source
        @maximum = maximum
        @location = location
      end

      # @rbs () -> String
      def rewrite
        rewritten = mutable_binary_source_copy
        return rewritten.force_encoding(@source.encoding) unless @source.match?(/@(?:\$|\d+)/)

        replacements = semantic_references.map do |offset, spelling|
          [offset, spelling.bytesize, replacement_for(spelling)]
        end #: Array[[Integer, Integer, String]]
        replacements.reverse_each do |offset, length, replacement|
          # `@$and` is two tokens, but `_ibex_locationand` is one.
          separator = rewritten.byteslice(offset + length, 1)&.match?(/[\w?!]/) ? " " : ""
          rewritten[offset, length] = replacement + separator
        end
        rewritten.force_encoding(@source.encoding)
      end

      # @rbs () -> bool
      def rewrites?
        @source.match?(/@(?:\$|\d+)/) && !semantic_references.empty?
      end

      # @rbs () -> bool
      def references?
        return true if rewrites?
        return false unless @source.match?(/\b(?:loc|result_loc)\b/)

        require "ripper"
        tokens = Object.const_get(:Ripper).__send__(:lex, lexable_source)
        tokens.any? do |_position, type, token, _state|
          type == :on_ident && SEMANTIC_HELPERS.include?(token)
        end
      end

      private

      # @rbs () -> String
      def mutable_binary_source_copy
        String.new(encoding: Encoding::BINARY).replace(@source.b)
      end

      # @rbs () -> Array[[Integer, String]]
      def semantic_references
        require "ripper"

        offsets = line_offsets
        tokens = Object.const_get(:Ripper).__send__(:lex, lexable_source)
        # @type var tokens: Array[[[Integer, Integer], Symbol, String, Object?]]
        tokens.filter_map do |position, type, _token, _state|
          next unless type == :on_ident

          line, column = position
          offset = offsets.fetch(line - 1) + column
          spelling = @source.b.byteslice(offset..)&.match(/\A@(?:\$|\d+)/)&.[](0)
          [offset, spelling] if spelling
        end
      end

      # Give every Ripper implementation syntactically valid input while
      # preserving byte offsets and lexical string/comment boundaries.
      # @rbs () -> String
      def lexable_source
        @source.gsub(/@(?:\$|\d+)/) { |spelling| "_" * spelling.bytesize }
      end

      # @rbs () -> Array[Integer]
      def line_offsets
        offset = 0
        @source.lines.map do |line|
          current = offset
          offset += line.bytesize
          current
        end
      end

      # @rbs (String spelling) -> String
      def replacement_for(spelling)
        return "_ibex_location" if spelling == "@$"

        index = spelling.delete_prefix("@").to_i
        if index.zero? || index > @maximum
          raise Ibex::Error,
                "#{@location[:file]}:#{@location[:line]}:#{@location[:column]}: " \
                "semantic location #{spelling} is outside 1..#{@maximum}"
        end

        "_ibex_locations[#{index - 1}]"
      end
    end
  end
end
