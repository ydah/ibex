# frozen_string_literal: true
# rbs_inline: enabled

require_relative "eager_reductions"
require_relative "recovery_reductions"

module Ibex
  module LALR
    # Moves a state stack over one token as the runtime does, also through error recovery.
    # Throws the production to `:repeated` if the reductions before the token never end.
    class ReductionLoopStack
      # The runtime stays in recovery until it has shifted this many tokens.
      RECOVERY_SHIFTS = 3 #: Integer

      # @rbs @automaton: IR::Automaton
      # @rbs @productions: Array[IR::Production]
      # @rbs @eager: Hash[Integer, IR::reduce_action]
      # @rbs @recovery: Hash[Integer, [Integer, Array[Integer]]]
      # @rbs @error: Integer?
      # @rbs @eof: Integer?

      # @rbs (IR::Automaton automaton) -> void
      def initialize(automaton)
        @automaton = automaton
        grammar = automaton.grammar
        @productions = grammar.productions
        @eager = EagerReductions.select(automaton)
        @recovery = RecoveryReductions.select(automaton)
        @error = grammar.symbol("error")&.id
        @eof = grammar.symbol("$eof")&.id
      end

      # The stack and the shifts left in recovery after the token, or nil if the parser ends.
      # @rbs (Array[Integer] stack, Integer token, Integer shifts) -> [Array[Integer], Integer]?
      def follow(stack, token, shifts)
        outcome = read(stack, token, shifts.zero? ? :parse : :recover)
        return [stack, [shifts - 1, 0].max] if outcome == :shift

        recover(stack, token, shifts) if outcome == :error
      end

      # Run the reductions before the token on the stack, and shift the token if possible.
      # @rbs (Array[Integer] stack, Integer token, :parse | :recover | :unwind mode) -> (:shift | :error | :end)
      def read(stack, token, mode)
        floor = stack.length - 1
        visited = {} #: Hash[Array[Integer], bool]
        loop do
          action = action_for(stack.last, token, mode)
          return finish(stack, action) unless action[:type] == :reduce

          reduce = action #: IR::reduce_action
          production = @productions.fetch(reduce[:production])
          return :end if production.rhs.length >= stack.length

          stack.pop(production.rhs.length)
          floor = [floor, stack.length].min
          target = @automaton.states.fetch(stack.last).gotos[production.lhs]
          return :end unless target

          # The states above the floor were on top for this token, so the same reductions follow again.
          repeated = stack.drop(floor).include?(target)
          stack << target
          throw :repeated, production if repeated || visited[stack]

          visited[stack.dup] = true
        end
      end

      private

      # @rbs (Array[Integer] stack, IR::parser_action action) -> (:shift | :error | :end)
      def finish(stack, action)
        return action[:type] == :error ? :error : :end unless action[:type] == :shift

        shift = action #: IR::shift_action
        stack << shift[:state]
        :shift
      end

      # @rbs (Array[Integer] stack, Integer token, Integer shifts) -> [Array[Integer], Integer]?
      def recover(stack, token, shifts)
        if shifts < RECOVERY_SHIFTS
          read(stack, token, :unwind) if shifts.zero?
          return unless shift_error(stack)

          outcome = read(stack, token, :recover)
          return [stack, RECOVERY_SHIFTS - 1] if outcome == :shift
          return unless outcome == :error
        end
        # The runtime discards the token here, but it stops at the end of the input.
        [stack, RECOVERY_SHIFTS] if token != @eof && shift_error(stack)
      end

      # @rbs (Array[Integer] stack) -> Array[Integer]?
      def shift_error(stack)
        until stack.empty?
          action = @automaton.states.fetch(stack.last).actions[@error]
          if action && action[:type] == :shift
            shift = action #: IR::shift_action
            return stack << shift[:state]
          end
          stack.pop
        end
      end

      # @rbs (Integer state_id, Integer token, :parse | :recover | :unwind mode) -> IR::parser_action
      def action_for(state_id, token, mode)
        action = table_action(state_id, token) unless mode == :unwind
        action = recovery_action(state_id, token) if mode != :parse && (action.nil? || action[:type] == :error)
        action || { type: :error }
      end

      # @rbs (Integer state_id, Integer token) -> IR::parser_action?
      def table_action(state_id, token)
        state = @automaton.states.fetch(state_id)
        @eager[state_id] || state.actions[token] || state.default_action
      end

      # @rbs (Integer state_id, Integer token) -> IR::parser_action?
      def recovery_action(state_id, token)
        production, rejected = @recovery[state_id]
        { type: :reduce, production: production } if production && !rejected&.include?(token)
      end
    end
  end
end
