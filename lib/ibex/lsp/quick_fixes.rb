# frozen_string_literal: true

module Ibex
  module LSP
    # Offers to replace a misspelled name when the message of a diagnostic suggests a similar one,
    # to declare the terminal of a lexer rule, and to select the extended mode in a grammar that needs it.
    class QuickFixes
      SUGGESTION = /([A-Za-z_]\w*); did you mean `?([A-Za-z_]\w*)`?\?\z/ #: Regexp
      DECLARATION = /; declare it with `(token [A-Za-z_]\w*)`\z/ #: Regexp
      EXTENDED_MODE = "ibex.extended_mode" #: String

      # @rbs (DocumentStore store, String path) -> void
      def initialize(store, path)
        @store = store
        @path = path
      end

      # @rbs (Array[Object?] diagnostics) -> Array[lsp_object]
      def call(diagnostics)
        snapshot = @store.snapshot_for(@path)
        document = snapshot&.fetch(:document)
        return [] unless snapshot && document

        version = snapshot.fetch(:version) if snapshot.fetch(:open)
        diagnostics.filter_map { |diagnostic| fix(diagnostic, document, version) if diagnostic.is_a?(Hash) }
      end

      private

      # @rbs (Hash[untyped, untyped] diagnostic, Frontend::SourceDocument document, Integer? version) -> lsp_object?
      def fix(diagnostic, document, version)
        return extended_mode_fix(diagnostic, document, version) if diagnostic["code"] == EXTENDED_MODE

        message = diagnostic["message"].to_s
        codec = PositionCodec.new(document.source)
        declaration = message[DECLARATION, 1]
        return declaration_fix(diagnostic, document, codec, version, declaration) if declaration

        match = message.match(SUGGESTION)
        return unless match

        span = misspelled(document, codec.byte_offset(diagnostic.dig("range", "start")), match[1])
        return unless span

        action(diagnostic, version, "Change to `#{match[2]}`", codec.range(span), match[2])
      rescue ArgumentError
        nil # The document changed after the diagnostic.
      end

      # Add the declaration before the lexer section that has the diagnostic.
      # @rbs (Hash[untyped, untyped] diagnostic, Frontend::SourceDocument document, PositionCodec codec,
      #   Integer? version, String declaration) -> lsp_object?
      def declaration_fix(diagnostic, document, codec, version, declaration)
        name = misspelled(document, codec.byte_offset(diagnostic.dig("range", "start")), declaration.split.last)
        lexer = document.tokens.find { |token| token.type == :identifier && token.value == "lexer" }&.span
        return unless name && lexer && lexer.start_byte < name.start_byte

        indent = document.source.lines.fetch(lexer.start.line - 1)[/\A[ \t]*/]
        point = codec.position(lexer.start_byte)
        action(diagnostic, version, "Add `#{declaration}`", { "start" => point, "end" => point },
               "#{declaration}\n#{indent}")
      end

      # @rbs (Hash[untyped, untyped] diagnostic, Frontend::SourceDocument document, Integer? version) -> lsp_object?
      def extended_mode_fix(diagnostic, document, version)
        ast = document.ast
        return unless ast.is_a?(Frontend::AST::Root) && !ast.extended_loc

        name = 1
        name += 2 while %i[scope <].include?(document.tokens[name + 1]&.type)
        header = document.tokens.fetch(name).span
        return unless header

        point = PositionCodec.new(document.source).position(header.end_byte)
        action(diagnostic, version, "Add `pragma extended`", { "start" => point, "end" => point }, "\npragma extended")
      end

      # @rbs (Hash[untyped, untyped] diagnostic, Integer? version, String title, lsp_object range, String? text) ->
      #   lsp_object
      def action(diagnostic, version, title, range, text)
        edit = { "range" => range, "newText" => text }
        {
          "title" => title, "kind" => "quickfix", "isPreferred" => true, "diagnostics" => [diagnostic],
          "edit" => { "documentChanges" => [
            { "textDocument" => { "uri" => @store.uri_for(@path), "version" => version }, "edits" => [edit] }
          ] }
        }
      end

      # Some errors start at the declaration or the alternative that has the name.
      # @rbs (Frontend::SourceDocument document, Integer offset, String? name) -> Frontend::SourceSpan?
      def misspelled(document, offset, name)
        document.tokens.each do |token|
          span = token.span
          return span if span && span.start_byte >= offset && token.type == :identifier && token.value == name
        end
        nil
      end
    end
  end
end
