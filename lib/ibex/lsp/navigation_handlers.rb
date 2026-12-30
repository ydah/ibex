# frozen_string_literal: true

module Ibex
  module LSP
    # Serves symbol navigation, rename, and hover requests.
    module NavigationHandlers
      include RequestSupport

      private

      # @rbs (lsp_object? raw_params) -> Array[lsp_object]
      def definition(raw_params)
        with_index(raw_params) { |index, path, position| index.definition(path, position) } #: Array[lsp_object]
      end

      # @rbs (lsp_object? raw_params) -> Array[lsp_object]
      def references(raw_params)
        params = params_hash(raw_params)
        context = hash_member(params, "context")
        include_declaration = context["includeDeclaration"] == true
        with_index(params) do |index, path, position|
          index.references(path, position, include_declaration: include_declaration)
        end #: Array[lsp_object]
      end

      # @rbs (lsp_object? raw_params) -> lsp_object?
      def prepare_rename(raw_params)
        with_index(raw_params) { |index, path, position| index.prepare_rename(path, position) } #: lsp_object?
      end

      # @rbs (lsp_object? raw_params) -> lsp_object
      def rename(raw_params)
        params = params_hash(raw_params)
        new_name = string_member(params, "newName")
        with_index(params) { |index, path, position| index.rename(path, position, new_name) } #: lsp_object
      end

      # @rbs (lsp_object? raw_params) -> lsp_object?
      def hover(raw_params)
        with_index(raw_params) do |index, path, position|
          index.hover(path, position) || ActionValueHover.new(store, path).hover(position) ||
            ParserConfigurationAssistance.new(store, path).hover(position)
        end #: lsp_object?
      end

      # @rbs (lsp_object? raw_params) -> Array[lsp_object]
      def document_highlight(raw_params)
        with_index(raw_params) { |index, path, position| index.highlights(path, position) } #: Array[lsp_object]
      end

      # @rbs (lsp_object? raw_params) -> Array[lsp_object]
      def document_symbol(raw_params)
        path = document_path(raw_params)
        SymbolIndex.new(store, path).document_symbols(path)
      end

      # @rbs (lsp_object? raw_params) -> Array[lsp_object]
      def folding_range(raw_params)
        path = document_path(raw_params)
        SymbolIndex.new(store, path).folding_ranges(path)
      end

      # @rbs (lsp_object? raw_params) -> lsp_object
      def semantic_tokens(raw_params)
        { "data" => SemanticTokens.new(store, document_path(raw_params)).data }
      end

      # @rbs (lsp_object? raw_params) -> Array[lsp_object]
      def workspace_symbol(raw_params)
        require_running!
        WorkspaceSymbols.new(store).matching(string_member(params_hash(raw_params), "query"))
      end

      # @rbs (lsp_object? raw_params) -> lsp_object
      def completion(raw_params)
        require_running!
        params = params_hash(raw_params)
        document = hash_member(params, "textDocument")
        path = workspace.path(string_member(document, "uri"))
        position = hash_member(params, "position")
        settings = ParserConfigurationAssistance.new(store, path).completion(position)
        return settings unless settings["items"] == []

        settings.merge("items" => SymbolCompletion.new(store, path).items(position))
      rescue ArgumentError => e
        raise ProtocolError.new(e.message, code: -32_602)
      end

      # @rbs (lsp_object? raw_params) -> Array[lsp_object]
      def code_action(raw_params)
        path = document_path(raw_params)
        context = hash_member(params_hash(raw_params), "context")
        only = context["only"]
        return [] if only.is_a?(Array) && !only.include?("quickfix")

        diagnostics = context["diagnostics"]
        diagnostics.is_a?(Array) ? QuickFixes.new(store, path).call(diagnostics) : []
      rescue ArgumentError => e
        raise ProtocolError.new(e.message, code: -32_602)
      end

      # @rbs (lsp_object? raw_params) { (SymbolIndex, String, lsp_object) -> Object? } -> Object?
      def with_index(raw_params)
        require_running!
        params = params_hash(raw_params)
        document = hash_member(params, "textDocument")
        path = workspace.path(string_member(document, "uri"))
        position = hash_member(params, "position")
        yield SymbolIndex.new(store, path), path, position
      rescue ArgumentError => e
        raise ProtocolError.new(e.message, code: -32_602)
      end
    end
  end
end
