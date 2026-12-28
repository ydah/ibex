# frozen_string_literal: true

module Ibex
  module ErrorMessages
    # Finds the states that can report a syntax error. It joins stacks that end in the same state, so it may keep a
    # state that no sentence reaches, but it never drops one that a sentence does reach.
    class ReachableErrors
      # @rbs @automaton: IR::Automaton
      # @rbs @eager_reductions: Hash[Integer, IR::reduce_action]
      # @rbs @terminals: Array[Integer]
      # @rbs @predecessors: Hash[Integer, Array[Integer]]
      # @rbs @lookaheads: Hash[Integer, Integer]
      # @rbs @returns: Hash[Integer, Hash[Integer, Integer]]
      # @rbs @work: Array[[Integer, Integer]]

      # @rbs (IR::Automaton automaton, eager_reductions: Hash[Integer, IR::reduce_action],
      #   terminals: Array[Integer]) -> void
      def initialize(automaton, eager_reductions:, terminals:)
        @automaton = automaton
        @eager_reductions = eager_reductions
        @terminals = terminals
        @predecessors = predecessors
        @lookaheads = Hash.new(0)
        @returns = {}
        @work = []
      end

      # @rbs () -> Array[Integer]
      def states
        errors = {} #: Hash[Integer, bool]
        every_terminal = @terminals.sum { |id| 1 << id }
        @automaton.entry_states.each_value { |state| reach(state, every_terminal) }
        until @work.empty?
          state, lookaheads = @work.shift || raise(Ibex::Error, "missing reachable state")
          @returns[state]&.each { |lhs, returned| follow_goto(state, lhs, returned) }
          reductions = step(state, lookaheads, every_terminal, errors)
          reductions.each { |production, reduced| reduce(state, production, reduced) }
        end
        errors.keys.sort
      end

      private

      # @rbs () -> Hash[Integer, Array[Integer]]
      def predecessors
        pairs = @automaton.states.flat_map { |state| state.transitions.values.map { |target| [target, state.id] } }
        pairs.group_by(&:first).transform_values { |edges| edges.map(&:last).uniq }
      end

      # @rbs (Integer state, Integer lookaheads) -> void
      def reach(state, lookaheads)
        added = lookaheads & ~@lookaheads[state]
        return if added.zero?

        @lookaheads[state] |= added
        @work << [state, added]
      end

      # @rbs (Integer state, Integer lookaheads, Integer every_terminal, Hash[Integer, bool] errors) ->
      #   Hash[Integer, Integer]
      def step(state, lookaheads, every_terminal, errors)
        reductions = Hash.new(0) #: Hash[Integer, Integer]
        row = @automaton.states.fetch(state)
        actions_for(state, row, lookaheads) do |action, bits|
          case action && action[:type]
          when nil, :error then errors[state] = true
          when :shift
            shift = action #: IR::shift_action
            reach(shift[:state], every_terminal)
          when :reduce
            reduce = action #: IR::reduce_action
            reductions[reduce[:production]] |= bits
          end
        end
        reductions
      end

      # Yields each action with the lookaheads that select it. The default action takes all others at once.
      # @rbs (Integer state, IR::AutomatonState row, Integer lookaheads) {
      #   (IR::parser_action?, Integer) -> void } -> void
      def actions_for(state, row, lookaheads)
        eager = @eager_reductions[state]
        return yield(eager, lookaheads) if eager

        rest = lookaheads
        row.actions.each do |id, action|
          next if lookaheads[id].zero?

          rest ^= 1 << id
          yield action, 1 << id
        end
        yield row.default_action, rest unless rest.zero?
      end

      # @rbs (Integer state, Integer production_id, Integer lookaheads) -> void
      def reduce(state, production_id, lookaheads)
        production = @automaton.grammar.productions.fetch(production_id)
        origins = [state]
        production.rhs.length.times { origins = origins.flat_map { |id| @predecessors.fetch(id, []) }.uniq }
        origins.each do |origin|
          returned = (@returns[origin] ||= Hash.new(0))
          returned[production.lhs] |= lookaheads
          follow_goto(origin, production.lhs, lookaheads) unless @lookaheads[origin].zero?
        end
      end

      # @rbs (Integer state, Integer lhs, Integer lookaheads) -> void
      def follow_goto(state, lhs, lookaheads)
        target = @automaton.states.fetch(state).gotos[lhs]
        reach(target, lookaheads) if target
      end
    end
  end
end
