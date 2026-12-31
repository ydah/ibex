# frozen_string_literal: true

module Ibex
  module LSP
    # Indexes the named lexer states and the code that selects or compares them.
    module SymbolIndexLexerStates
      STATE_REFERENCE =
        /\b(?:push_state(?:\s*\(\s*|\s+)|lexer_state\s*[=!]?=\s*):([A-Za-z_][A-Za-z0-9_]*)/ #: Regexp

      # The names that the first group of the pattern finds in Ruby code, with their positions.
      # @rbs (Frontend::SourceDocument document, Regexp pattern) -> Array[[String, Frontend::SourceSpan]]
      def self.references(document, pattern)
        document.tokens.flat_map do |token|
          span = token.span
          next [] unless span && %i[action user_code].include?(token.type)

          code = document.slice(span)
          found = [] #: Array[[String, Frontend::SourceSpan]]
          code.scan(pattern) do
            match = Regexp.last_match #: MatchData
            start = span.start_byte + code[0...match.begin(1)].to_s.bytesize
            found << [match[1].to_s, document.span(start, start + match[1].to_s.bytesize)]
          end
          found
        end
      end

      # Code can use the name of a state in ways that the index does not know, such as in a `case`.
      # @rbs (Hash[String, Frontend::SourceDocument] documents, Array[SymbolOccurrence] occurrences,
      #   SymbolOccurrence occurrence) -> void
      def self.validate_rename(documents, occurrences, occurrence)
        return unless occurrence.kind == :lexer_state

        name = occurrence.name
        known = occurrences.map { |entry| [entry.path, entry.span.start_byte] }
        documents.each do |path, document|
          references(document, /(?<![:\w]):(#{name})(?!\w)/).map(&:last).each do |span|
            next if known.include?([path, span.start_byte])

            line = document.source.byteslice(0, span.start_byte).to_s.count("\n") + 1
            place = "#{File.basename(path)}:#{line}"
            raise ProtocolError.new(
              "rename the lexer state by hand; #{place} may use :#{name} for something else", code: -32_602
            )
          end
        end
      end

      private

      # @rbs () -> void
      def collect_state_references
        # @type self: SymbolIndexBuilder
        names = @occurrences.filter_map { |entry| entry.name if entry.kind == :lexer_state }
        return if names.empty?

        @documents.each do |path, document|
          SymbolIndexLexerStates.references(document, STATE_REFERENCE).each do |name, span|
            add_lexer_state(path, span, name, :reference) if names.include?(name)
          end
        end
      end

      # @rbs (String path, Frontend::SourceDocument document, Array[Frontend::AST::lexer_entry] definitions) -> void
      def collect_state_definitions(path, document, definitions)
        # @type self: SymbolIndexBuilder
        definitions.each do |definition|
          next unless definition.is_a?(Frontend::AST::LexerState)

          name = tokens_between(document, definition.loc, nil).find { |token| token.value == definition.name }
          span = name&.span
          add_lexer_state(path, span, definition.name, :definition) if span
        end
      end

      # @rbs (String path, Frontend::SourceSpan span, String name, Symbol role) -> void
      def add_lexer_state(path, span, name, role)
        # @type self: SymbolIndexBuilder
        data = {} #: symbol_data
        add_occurrence(name: name, kind: :lexer_state, role: role, key: [:lexer_state, name],
                       path: path, span: span, data: data)
      end
    end
  end
end
