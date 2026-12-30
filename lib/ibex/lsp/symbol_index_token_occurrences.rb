# frozen_string_literal: true

module Ibex
  module LSP
    # Adds the names of a document with a syntax error, which has no AST, to the symbol index.
    module SymbolIndexTokenOccurrences
      KINDS = { "function" => :rule, "enumMember" => :terminal, "parameter" => :parameter }
              .freeze #: Hash[String?, Symbol]

      private

      # @rbs (String path, Frontend::SourceDocument document) -> void
      def collect_token_definitions(path, document)
        # @type self: SymbolIndexBuilder
        names = TokenClassifier.new(document).rule_names
        names.each { |name| @global_kinds[name] ||= :rule }
        collect_token_occurrences(path, document, names, :definition)
        terminals = @occurrences.select { |entry| entry.path == path && entry.kind == :terminal }
        terminals.each { |entry| @global_kinds[entry.name] ||= :terminal }
      end

      # @rbs (String path, Frontend::SourceDocument document) -> void
      def collect_token_references(path, document)
        # @type self: SymbolIndexBuilder
        names = @global_kinds.select { |_, kind| kind == :rule }.keys
        collect_token_occurrences(path, document, names, :reference)
      end

      # @rbs (String path, Frontend::SourceDocument document, Array[String] rules, Symbol role) -> void
      def collect_token_occurrences(path, document, rules, role)
        # @type self: SymbolIndexBuilder
        rule_id = 0
        kinds = TokenClassifier.new(document).kinds(rules)
        document.tokens.zip(kinds).each_with_index do |(token, (type, declared)), index|
          kind = KINDS[type]
          span = token.span
          next unless kind && span

          rule_id = span.start_byte if kind == :rule && declared
          next unless declared == (role == :definition)

          name = token.value.to_s
          key = kind == :parameter ? parameter_key(path, rule_id, name) : global_key(name)
          data = kind == :rule && declared ? token_rule_data(document.tokens, index) : symbol_data(kind, name)
          add_occurrence(name: name, kind: kind, role: role, key: key, path: path, span: span, data: data)
        end
      end

      # @rbs (Array[Frontend::Token] tokens, Integer index) -> symbol_data
      def token_rule_data(tokens, index)
        # @type self: SymbolIndexBuilder
        name = tokens.fetch(index).value.to_s
        inline = index.positive? && tokens.fetch(index - 1).type == :inline
        parameters = [] #: Array[String]
        if tokens[index + 1]&.type == :"("
          formals = tokens.drop(index + 2).take_while { |token| token.type != :")" }
          parameters = formals.select { |token| token.type == :identifier }.map { |token| token.value.to_s }
        end
        signature = rule_signature(name, parameters, inline)
        @rule_data[name] ||= { signature: signature, inline: inline, parameters: parameters }
      end
    end
  end
end
