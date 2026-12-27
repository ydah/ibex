# frozen_string_literal: true

module Ibex
  module LSP
    # Completes rule and terminal names. It reads tokens, not the AST, so it also works in an unfinished grammar.
    class SymbolCompletion
      DECLARATIONS = %w[
        start left right nonassoc precedence convert display on_error_reduce type
      ].freeze #: Array[String]
      FUNCTION = 3 #: Integer
      CONSTANT = 21 #: Integer

      # @rbs (DocumentStore store, String path) -> void
      def initialize(store, path)
        @store = store
        @path = path
      end

      # @rbs (lsp_object position) -> Array[lsp_object]
      def items(position)
        document = @store.snapshot_for(@path)&.fetch(:document)
        return [] unless document

        offset = PositionCodec.new(document.source).byte_offset(position)
        return [] unless symbol_position?(document, offset)

        rules = [] #: Array[String]
        terminals = [] #: Array[String]
        @store.files_for(@path).each do |file|
          entry = file == @path ? document : @store.snapshot_for(file)&.fetch(:document)
          collect_names(entry, file == @path ? offset : nil, rules, terminals) if entry
        end
        completion_items(rules, FUNCTION, "rule") + completion_items(terminals - rules, CONSTANT, "terminal")
      end

      private

      # @rbs (Frontend::SourceDocument document, Integer? cursor, Array[String] rules, Array[String] terminals) -> void
      def collect_names(document, cursor, rules, terminals)
        tokens = document.tokens.drop_while { |token| token.location.line == document.tokens.fetch(0).location.line }
        tokens.each_with_index do |token, index|
          next unless token.type == :identifier && !under_cursor?(token, cursor)

          name = token.value.to_s
          if rule_name?(tokens, index)
            rules << name
          elsif name.match?(/\A[A-Z]/)
            terminals << name
          end
        end
      end

      # @rbs (Array[Frontend::Token] tokens, Integer index) -> bool
      def rule_name?(tokens, index)
        previous = tokens[index - 1] if index.positive?
        token = tokens.fetch(index)
        return false unless previous.nil? || previous.value == "%inline" || previous.location.line < token.location.line

        following = tokens[index + 1]
        following = tokens.drop(index).drop_while { |entry| entry.type != :")" }[1] if following&.type == :"("
        following&.type == :":"
      end

      # @rbs (Frontend::Token token, Integer? cursor) -> bool
      def under_cursor?(token, cursor)
        span = token.span
        !cursor.nil? && !span.nil? && cursor.between?(span.start_byte, span.end_byte)
      end

      # @rbs (Frontend::SourceDocument document, Integer offset) -> bool
      def symbol_position?(document, offset)
        before = document.tokens.take_while do |token|
          token.type != :eof && (token.span&.start_byte || offset) < offset
        end
        last = before.last
        return false unless last && outside_text?(document.source, last, offset)

        rule = before.index { |token| token.value == "rule" }
        return before.drop(rule + 1).none? { |token| token.value == "end" } if rule

        line = document.source.byteslice(0, offset).to_s.count("\n") + 1
        declaration_line?(before.select { |token| token.location.line == line })
      end

      # @rbs (Array[Frontend::Token] tokens) -> bool
      def declaration_line?(tokens)
        tokens.length > 1 && DECLARATIONS.include?(tokens.fetch(0).value.to_s.delete_prefix("%"))
      end

      # Whether the offset is not inside an action, a literal, user code, or a comment, finished or not.
      # @rbs (String source, Frontend::Token last, Integer offset) -> bool
      def outside_text?(source, last, offset)
        finish = last.span&.end_byte || offset
        return last.type == :identifier if offset < finish

        gap = source.byteslice(finish, offset - finish).to_s.gsub(%r{#[^\n]*\n|/\*.*?\*/}m, "")
        !gap.match?(%r{[#\{'"]|/\*})
      end

      # @rbs (Array[String] names, Integer kind, String detail) -> Array[lsp_object]
      def completion_items(names, kind, detail)
        names.uniq.map { |name| { "label" => name, "kind" => kind, "detail" => detail } }
      end
    end
  end
end
