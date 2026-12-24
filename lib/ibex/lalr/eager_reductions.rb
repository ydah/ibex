# frozen_string_literal: true

module Ibex
  module LALR
    # Selects states that reduce before the parser requests another token.
    module EagerReductions
      LEXER_FEEDBACK = /\blexer_state\s*=/ #: Regexp
      LOCATION_REFERENCE = /@[$\d]|\bresult_loc\b/ #: Regexp

      # Compatible grammars drive handwritten lexers whose state may change in
      # any semantic action, so every state with one possible reduction must
      # run it before reading. A generated lexer exposes that dependency as an
      # explicit `lexer_state=` assignment.
      # @rbs (IR::Automaton automaton) -> Hash[Integer, IR::reduce_action]
      def self.select(automaton)
        grammar = automaton.grammar
        reductions = {} #: Hash[Integer, IR::reduce_action]
        return reductions if grammar.lexer.nil? && grammar.mode == :extended

        located = grammar.productions.any? { |production| production.action&.code&.match?(LOCATION_REFERENCE) }
        automaton.states.each_with_object(reductions) do |state, result|
          reduction = sole_reduction(state)
          next unless reduction

          production = grammar.productions.fetch(reduction.fetch(:production))
          result[state.id] = reduction if eager?(grammar, production, located: located)
        end
      end

      # An empty production takes its location from the lookahead, so location
      # users keep reading the next token before reducing one.
      # @rbs (IR::Grammar grammar, IR::Production production, located: bool) -> bool
      def self.eager?(grammar, production, located:)
        return production.action&.code&.match?(LEXER_FEEDBACK) || false if grammar.lexer

        !(located && production.rhs.empty?)
      end
      private_class_method :eager?

      # A nonassociative conflict rejects its token, so the parser must read that token before it reduces.
      # @rbs (IR::AutomatonState state) -> IR::reduce_action?
      def self.sole_reduction(state)
        return if state.conflicts.any? { |conflict| conflict[:resolution][:chose].to_s == "error" }

        default_action = state.default_action
        candidates = default_action ? [default_action, *state.actions.values] : state.actions.values
        actions = candidates.reject { |action| action[:type] == :error }.uniq
        action = actions.first
        return unless action && actions.one? && action[:type] == :reduce

        action #: IR::reduce_action
      end
      private_class_method :sole_reduction
    end
  end
end
