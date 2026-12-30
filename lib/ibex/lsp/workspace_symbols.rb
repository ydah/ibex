# frozen_string_literal: true

module Ibex
  module LSP
    # Finds terminals and rules by name in the open grammars and the files that they include.
    class WorkspaceSymbols
      # @rbs (DocumentStore store) -> void
      def initialize(store)
        @store = store
        @codecs = {} #: Hash[String, PositionCodec]
      end

      # @rbs (String query) -> Array[lsp_object]
      def matching(query)
        occurrences, documents = SymbolIndexBuilder.new(@store, @store.active_files).build
        definitions = occurrences.select do |entry|
          entry.role == :definition && DocumentOutline::SYMBOL_KINDS.key?(entry.kind) && match?(entry.name, query)
        end
        definitions.sort_by { |entry| [entry.name, entry.path, entry.span.start_byte] }.map do |entry|
          codec = @codecs[entry.path] ||= PositionCodec.new(documents.fetch(entry.path).source)
          { "name" => entry.name, "kind" => DocumentOutline::SYMBOL_KINDS.fetch(entry.kind),
            "location" => { "uri" => @store.uri_for(entry.path), "range" => codec.range(entry.span) } }
        end
      end

      private

      # Whether the characters of the query occur in the name in the same order.
      # @rbs (String name, String query) -> bool
      def match?(name, query)
        rest = name.downcase
        query.downcase.each_char.all? do |character|
          _, found, rest = rest.partition(character)
          !found.empty?
        end
      end
    end
  end
end
