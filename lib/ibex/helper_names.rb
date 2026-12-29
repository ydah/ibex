# frozen_string_literal: true
# rbs_inline: enabled

require "digest"
require_relative "ir/serialize"

module Ibex
  # Identifies the nonterminals that normalization adds, such as `$star_1`, when two grammars are compared.
  # Their numbers change when another one is added, so they are recognized by their alternatives.
  module HelperNames
    NAME = /\A(\$\w+)_\d+\z/ #: Regexp
    MAX_DEPTH = 50 #: Integer
    MAX_LENGTH = 200 #: Integer
    private_constant :NAME, :MAX_DEPTH, :MAX_LENGTH

    class << self
      # Every symbol name by id, with the alternatives in place of the number, as in `$star(%empty | Y)`.
      # @rbs (IR::Grammar grammar) -> Hash[Integer, String]
      def labels(grammar)
        productions = grammar.productions.group_by(&:lhs)
        labels = {} #: Hash[Integer, String]
        grammar.symbols.each { |symbol| label(grammar, productions, symbol.id, labels, []) }
        labels
      end

      # Gives the added nonterminals of `before` the names of their counterparts in `after`.
      # @rbs (IR::Automaton before, IR::Automaton after) -> IR::Automaton
      def align(before, after)
        names = paired_names(before.grammar, after.grammar)
        return before if names.all? { |id, name| before.grammar.symbol_by_id(id)&.name == name }

        document = JSON.parse(IR::Serialize.dump(before.grammar))
        document.fetch("symbols").each { |symbol| symbol["name"] = names.fetch(symbol["id"], symbol["name"]) }
        grammar = IR::Serialize.load(JSON.generate(document)) #: IR::Grammar
        IR::Automaton.new(grammar: grammar, states: before.states, conflict_summary: before.conflict_summary,
                          algorithm: before.algorithm, entry_states: before.entry_states,
                          entry_construction: before.entry_construction)
      end

      private

      # @rbs (IR::Grammar grammar, Hash[Integer, Array[IR::Production]] productions, Integer id,
      #   Hash[Integer, String] labels, Array[Integer] path) -> String
      def label(grammar, productions, id, labels, path)
        known = labels[id]
        return known if known

        name = grammar.symbols.fetch(id).name
        kind = name[NAME, 1]
        return labels[id] = name unless kind
        return kind if path.include?(id) || path.length >= MAX_DEPTH

        alternatives = productions.fetch(id, []).map do |production|
          rhs = production.rhs - [id]
          rhs.map { |symbol| label(grammar, productions, symbol, labels, path + [id]) }.join(" ")
        end
        content = alternatives.map { |text| text.empty? ? "%empty" : text }.uniq.join(" | ")
        content = Digest::SHA256.hexdigest(content)[0, 12] if content.length > MAX_LENGTH
        labels[id] = "#{kind}(#{content})"
      end

      # @rbs (IR::Grammar before, IR::Grammar after) -> Hash[Integer, String]
      def paired_names(before, after)
        rest = identities(before)
        free = identities(after)
        names = {} #: Hash[Integer, String]
        [%i[label owner], %i[label], %i[kind owner]].each do |keys|
          candidates = free.group_by { |identity| identity.values_at(*keys) }
          rest = rest.reject do |identity|
            match = candidates[identity.values_at(*keys)]&.shift
            names[identity.fetch(:id)] = match.fetch(:name) if match
          end
          free = candidates.values.flatten
        end
        rest.each do |identity|
          name = identity.fetch(:name)
          names[identity.fetch(:id)] = after.symbol(name) ? "#{name}(old)" : name
        end
        names
      end

      # @rbs (IR::Grammar grammar) -> Array[Hash[Symbol, untyped]]
      def identities(grammar)
        labels = labels(grammar)
        users = {} #: Hash[Integer, Integer]
        grammar.productions.each do |production|
          production.rhs.each { |id| users[id] ||= production.lhs unless id == production.lhs }
        end
        grammar.symbols.filter_map do |symbol|
          kind = symbol.name[NAME, 1]
          next unless kind

          { id: symbol.id, name: symbol.name, kind: kind, label: labels[symbol.id],
            owner: owner(grammar, users, symbol.id) }
        end
      end

      # The rule of the grammar that contains the expression.
      # @rbs (IR::Grammar grammar, Hash[Integer, Integer] users, Integer id) -> String?
      def owner(grammar, users, id)
        seen = [] #: Array[Integer]
        current = id #: Integer?
        while current && !seen.include?(current)
          name = grammar.symbol_by_id(current)&.name
          return name unless name&.match?(NAME)

          seen << current
          current = users[current]
        end
      end
    end
  end
end
