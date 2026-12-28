# frozen_string_literal: true

module Ibex
  module LSP
    # Applies full-text LSP document notifications to the overlay-backed store.
    module DocumentHandlers
      include RequestSupport

      private

      # @rbs (lsp_value? raw_params) -> nil
      def did_open(raw_params)
        require_running!
        params = params_hash(raw_params)
        document = hash_member(params, "textDocument")
        publications = store.open(
          string_member(document, "uri"), integer_member(document, "version"), string_member(document, "text")
        )
        publish(publications)
        nil
      end

      # @rbs (lsp_value? raw_params) -> nil
      def did_change(raw_params)
        require_running!
        params = params_hash(raw_params)
        document = hash_member(params, "textDocument")
        changes = params["contentChanges"]
        first_change = changes.is_a?(Array) ? changes.first : nil
        unless changes.is_a?(Array) && changes.one? && first_change.is_a?(Hash) &&
               !first_change.key?("range") && !first_change.key?("rangeLength")
          raise ProtocolError.new("full sync requires exactly one range-free content change", code: -32_602)
        end

        change = changes.fetch(0) #: lsp_object
        source = string_member(change, "text")
        publications = store.change(
          string_member(document, "uri"), integer_member(document, "version"), source
        )
        publish(publications)
        nil
      end

      # @rbs (lsp_value? raw_params) -> nil
      def did_save(raw_params)
        require_running!
        params = params_hash(raw_params)
        document = hash_member(params, "textDocument")
        source = params["text"]
        unless source.nil? || source.is_a?(String)
          raise ProtocolError.new("saved document text must be a string", code: -32_602)
        end

        publish(store.save(string_member(document, "uri"), source: source))
        nil
      end

      # @rbs (lsp_value? raw_params) -> nil
      def did_close(raw_params)
        require_running!
        params = params_hash(raw_params)
        document = hash_member(params, "textDocument")
        publish(store.close(string_member(document, "uri")))
        nil
      end

      # A document that does not parse already has diagnostics, so it is left unchanged.
      # @rbs (lsp_value? raw_params) -> Array[lsp_object]
      def formatting(raw_params)
        path = document_path(raw_params)
        source = store.snapshot_for(path)&.fetch(:source)
        return [] unless source

        formatted = formatted_source(source, path)
        return [] if formatted == source

        codec = PositionCodec.new(source)
        [{ "range" => { "start" => codec.position(0), "end" => codec.position(source.bytesize) },
           "newText" => formatted }]
      end

      # @rbs (String source, String path) -> String
      def formatted_source(source, path)
        Frontend::Formatter.format(source, file: path, mode: store.mode_for(path))
      rescue Ibex::Error
        source
      end
    end
  end
end
