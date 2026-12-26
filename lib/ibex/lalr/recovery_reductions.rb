# frozen_string_literal: true

module Ibex
  module LALR
    # Selects the reductions that racc runs by default when a token is not valid in a state.
    module RecoveryReductions
      # Each value is a production and the tokens that a nonassociative conflict rejects without reducing.
      # @rbs (IR::Automaton automaton) -> Hash[Integer, [Integer, Array[Integer]]]
      def self.select(automaton)
        grammar = automaton.grammar
        error = grammar.symbol("error")
        reductions = {} #: Hash[Integer, [Integer, Array[Integer]]]
        return reductions if grammar.mode == :extended || !error
        return reductions if grammar.productions.none? { |production| production.rhs.include?(error.id) }

        terminal_count = grammar.terminals.length
        automaton.states.each_with_object(reductions) do |state, result|
          production = most_frequent_reduction(state, terminal_count)
          result[state.id] = [production, rejected_tokens(state, grammar)] if production
        end
      end

      # @rbs (IR::AutomatonState state, Integer terminal_count) -> Integer?
      def self.most_frequent_reduction(state, terminal_count)
        counts = Hash.new(0) #: Hash[Integer, Integer]
        state.actions.each_value { |action| count_reduction(counts, action, 1) }
        count_reduction(counts, state.default_action, terminal_count - state.actions.length)
        counts.min_by { |production, count| [-count, production] }&.first
      end
      private_class_method :most_frequent_reduction

      # @rbs (Hash[Integer, Integer] counts, IR::parser_action? action, Integer count) -> void
      def self.count_reduction(counts, action, count)
        return unless action && count.positive? && action[:type] == :reduce

        reduction = action #: IR::reduce_action
        counts[reduction[:production]] += count
      end
      private_class_method :count_reduction

      # @rbs (IR::AutomatonState state, IR::Grammar grammar) -> Array[Integer]
      def self.rejected_tokens(state, grammar)
        conflicts = state.conflicts.select { |conflict| conflict[:resolution][:chose].to_s == "error" }
        conflicts.filter_map { |conflict| grammar.symbol(conflict[:symbol])&.id }
      end
      private_class_method :rejected_tokens
    end
  end
end
