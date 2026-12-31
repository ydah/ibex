# frozen_string_literal: true

module Ibex
  module LSP
    # Indexes the names of right-hand-side values and the action code that reads them.
    module SymbolIndexNamedReferences
      # The local variables of an action, and the labels that end with a colon, with their byte offsets.
      # @rbs (String code, Array[String] names) -> Array[[String, Integer]]
      def self.identifiers(code, names)
        require "ripper"
        # A name is a local variable only after an assignment, so `a /b` is not the start of a regular expression.
        prefix = "#{names.map { |name| "#{name}=" }.join}nil;"
        lines = "#{prefix}#{code}".lines
        starts = lines.each_with_object([0]) { |line, sums| sums << (sums.fetch(-1) + line.bytesize) }
        tokens = Object.const_get(:Ripper).__send__(:lex, lines.join).reject { |token| token[1] == :on_sp }
        tokens.each_index.filter_map do |index|
          line, column = tokens[index][0]
          offset = starts.fetch(line - 1) + column - prefix.bytesize
          [tokens[index][2], offset] if offset >= 0 && variable?(tokens, index)
        end
      end

      # @rbs (Array[untyped] tokens, Integer index) -> bool
      def self.variable?(tokens, index)
        previous = tokens[index - 1][2]
        following = tokens[index + 1]&.fetch(2)
        case tokens[index][1]
        when :on_label then [nil, ",", "}", ")", "\n"].include?(following)
        when :on_ident
          return tokens[index - 3, 2].to_a.any? { |token| token[2] == "loc" } if previous == ":"

          !%w[. &. :: def].include?(previous) && following != "("
        else false
        end
      end
      private_class_method :variable?

      # @rbs (Array[SymbolOccurrence] occurrences, SymbolOccurrence occurrence, String new_name) -> void
      def self.validate_rename(occurrences, occurrence, new_name)
        return unless occurrence.kind == :label

        used = occurrences.select { |entry| entry.key == occurrence.key }.flat_map { |entry| entry.data[:used] }
        reserved = Normalizer::RESERVED_NAMES + Normalizer::RUBY_KEYWORDS
        message = if new_name.match?(/\A[A-Z]/) || reserved.include?(new_name)
                    "new name must be a name of a Ruby local variable"
                  elsif used.include?(new_name)
                    "rename collides with #{new_name} in an action"
                  elsif used.include?("#{occurrence.name}:")
                    "rename the value by hand; an action uses the short form #{occurrence.name}:"
                  end
        raise ProtocolError.new(message, code: -32_602) if message
      end

      # @rbs (Frontend::AST::item item) -> String?
      def self.value_name(item)
        case item
        when Frontend::AST::Optional, Frontend::AST::Star, Frontend::AST::Plus then value_name(item.item)
        when Frontend::AST::SymbolReference, Frontend::AST::ParameterizedReference, Frontend::AST::Group,
             Frontend::AST::SeparatedList
          item.named_reference
        end
      end

      private

      # @rbs (String path, Frontend::SourceDocument document, Frontend::AST::Alternative alternative,
      #   Frontend::Location? following) -> void
      def collect_named_references(path, document, alternative, following)
        # @type self: SymbolIndexBuilder
        items = named_items(alternative)
        return if items.empty?

        tokens = tokens_between(document, alternative.loc, following)
        reads = tokens.flat_map { |token| action_reads(document, token, items.keys) }
        scope = tokens.first&.span&.start_byte || 0
        { definition: name_definitions(tokens), reference: reads }.each do |role, places|
          places.select { |name, _span| items.key?(name) }.each do |name, span|
            data = { value: items.fetch(name), used: reads.map(&:first) } #: symbol_data
            add_occurrence(name: name, kind: :label, role: role, key: [:label, path, scope, name],
                           path: path, span: span, data: data)
          end
        end
      end

      # The identifiers after a colon.
      # @rbs (Array[Frontend::Token] tokens) -> Array[[String, Frontend::SourceSpan]]
      def name_definitions(tokens)
        tokens.drop(1).zip(tokens).filter_map do |token, colon|
          span = token.span
          [token.value.to_s, span] if colon&.type == :":" && span
        end
      end

      # The names of an alternative and the expressions that read their values.
      # @rbs (Frontend::AST::Alternative alternative) -> Hash[String, String]
      def named_items(alternative)
        names = {} #: Hash[String, String]
        alternative.items.grep_v(Frontend::AST::Empty).each_with_index do |item, index|
          name = SymbolIndexNamedReferences.value_name(item)
          names[name] = "val[#{index}]" if name
        end
        names
      end

      # @rbs (Frontend::SourceDocument document, Frontend::Token token, Array[String] names) ->
      #   Array[[String, Frontend::SourceSpan]]
      def action_reads(document, token, names)
        span = token.span
        return [] unless span && token.type == :action

        code = document.slice(span)
        opening = code.start_with?("{") ? 1 : 0
        body = code[opening..].to_s.delete_suffix("}")
        SymbolIndexNamedReferences.identifiers(body, names).map do |name, offset|
          start = span.start_byte + opening + offset
          [name, document.span(start, start + name.bytesize)]
        end
      end
    end
  end
end
