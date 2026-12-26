# frozen_string_literal: true
# rbs_inline: enabled

require "strscan"

module Ibex
  module BisonImport
    # Separates the declarations and the grammar rules of a Bison source.
    # Comments, literals, prologues, and braced code hide the directives and section markers inside them.
    # Offsets count bytes, because character offsets are slow in a long multibyte source.
    class Sections
      LITERAL_OR_COMMENT = %r{/\*.*?\*/|//[^\n]*|"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*'}m #: Regexp
      PROLOGUE = /%\{.*?%\}/m #: Regexp
      HIDDEN = Regexp.union(LITERAL_OR_COMMENT, PROLOGUE) #: Regexp
      PLAIN_TEXT = %r{[^/"'%\{\}]+|.}m #: Regexp
      DIRECTIVE = /%([A-Za-z][A-Za-z0-9_-]*)/ #: Regexp

      # @rbs!
      #   type declaration = { name: String, detail: String, line: Integer, column: Integer }

      # @rbs @source: String
      # @rbs @visible: String
      # @rbs @markers: Array[Integer]
      # @rbs @line_starts: Array[Integer]

      # @rbs (String source) -> void
      def initialize(source)
        @source = source.b
        @visible = +"".b
        @markers = []
        scan
        @line_starts = [0]
        @source.each_line { |line| @line_starts << (@line_starts.last.to_i + line.bytesize) }
      end

      # @rbs () -> bool
      def grammar?
        @markers.any?
      end

      # @rbs () -> Array[declaration]
      def declarations
        matches = [] #: Array[[String, Integer, Integer]]
        header = @visible[0...@markers.fetch(0)] || ""
        header.scan(DIRECTIVE) do |name,|
          match = Regexp.last_match || raise("directive match is missing")
          matches << [name.to_s.force_encoding(Encoding::UTF_8), match.begin(0).to_i, match.end(0).to_i]
        end
        matches.each_with_index.map do |(name, start, finish), index|
          following = matches[index + 1]&.fetch(1) || @markers.fetch(0)
          line, column = position(start)
          detail = text(finish, following).gsub(PROLOGUE, "")
          { name: name, detail: detail, line: line, column: column }
        end
      end

      # The grammar rules, indented so that columns on the line of the marker stay correct, and their first line.
      # @rbs () -> [String, Integer]
      def grammar
        start = @markers.fetch(0) + 2
        line, column = position(start)
        [(" " * (column - 1)) + text(start, @markers[1] || @source.bytesize), line]
      end

      private

      # @rbs () -> void
      def scan
        scanner = StringScanner.new(@source)
        depth = 0
        until scanner.eos? || @markers.length == 2
          if (hidden = scanner.scan(depth.zero? ? HIDDEN : LITERAL_OR_COMMENT))
            hide(hidden)
          elsif depth.zero? && scanner.skip(/%%/)
            @markers << @visible.length
            hide("%%")
          else
            depth = scan_text(scanner.scan(PLAIN_TEXT) || raise("Bison source text is missing"), depth)
          end
        end
      end

      # @rbs (String plain, Integer depth) -> Integer
      def scan_text(plain, depth)
        depth += 1 if plain == "{"
        depth.zero? ? @visible << plain : hide(plain)
        plain == "}" && depth.positive? ? depth - 1 : depth
      end

      # @rbs (String text) -> void
      def hide(text)
        @visible << text.gsub(/[^\n]/, " ")
      end

      # @rbs (Integer start, Integer finish) -> String
      def text(start, finish)
        (@source.byteslice(start, finish - start) || "").force_encoding(Encoding::UTF_8)
      end

      # @rbs (Integer offset) -> [Integer, Integer]
      def position(offset)
        line = @line_starts.bsearch_index { |start| start > offset } || @line_starts.length
        [line, offset - @line_starts.fetch(line - 1) + 1]
      end
    end
  end
end
