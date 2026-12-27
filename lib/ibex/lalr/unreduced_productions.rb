# frozen_string_literal: true
# rbs_inline: enabled

require_relative "unreachable_states"

module Ibex
  module LALR
    # Finds the productions that conflict resolution leaves without any reduction in a state that the parser reaches.
    module UnreducedProductions
      module_function

      # @rbs (IR::Automaton automaton) -> Array[IR::Production]
      def find(automaton)
        return [] if automaton.states.all? { |state| state.conflicts.empty? }

        reachable = UnreachableStates.reachable_states(automaton.states, automaton.entry_states.values)
        actions = reachable.flat_map do |id|
          state = automaton.states.fetch(id)
          [*state.actions.values, state.default_action].compact
        end
        reduced = actions.filter_map { |action| action[:production] if action[:type] == :reduce }
        productions = automaton.grammar.productions
        (reducible_ids(automaton) - reduced).sort.map { |id| productions.fetch(id) }
      end

      # @rbs (IR::Automaton automaton) -> Array[IR::grammar_warning]
      def warnings(automaton)
        find(automaton).map do |production|
          location = production.origin[:loc] #: IR::location?
          { type: :unreduced_production, symbol: automaton.grammar.symbol_by_id(production.lhs)&.name.to_s,
            loc: location }
        end
      end

      # @rbs (IR::Automaton automaton) -> Array[Integer]
      def reducible_ids(automaton)
        lengths = automaton.grammar.productions.map { |production| production.rhs.length }
        completed = automaton.states.flat_map(&:items).select do |item|
          item.production >= 0 && item.dot == lengths.fetch(item.production) && item.lookaheads.any?
        end
        completed.map(&:production).uniq
      end
    end
  end
end
