# frozen_string_literal: true
# rbs_inline: enabled

require_relative "eager_reductions"

module Ibex
  module LALR
    # Finds a short input on which the parser repeats reductions forever and never reads the next token.
    # Only a resolved conflict in a grammar that derives a nonterminal from itself allows this.
    class ReductionLoop
      MAX_STACKS = 5_000 #: Integer
      # Stacks that agree on this many top states are searched once.
      COMPARED_STATES = 4 #: Integer

      # @rbs @automaton: IR::Automaton
      # @rbs @grammar: IR::Grammar

      # @rbs (IR::Automaton automaton) -> void
      def initialize(automaton)
        @automaton = automaton
        @grammar = automaton.grammar
        @eager = EagerReductions.select(automaton) #: Hash[Integer, IR::reduce_action]
      end

      # @rbs () -> { production: IR::Production, tokens: Array[String] }?
      def call
        return if @automaton.states.all? { |state| state.conflicts.empty? } || !suspicious?

        queue = [] #: Array[[Array[Integer], Array[String]]]
        visited = {} #: Hash[Array[Integer], bool]
        @automaton.entry_states.each_value { |state| enqueue(queue, visited, [state], []) }
        queue.each do |stack, prefix|
          terminals.each do |terminal|
            tokens = prefix + [terminal.name]
            result = read(stack, terminal.id)
            return { production: result, tokens: tokens } if result.is_a?(IR::Production)

            enqueue(queue, visited, result, tokens) if result
          end
        end
        nil
      end

      private

      # @rbs (Array[[Array[Integer], Array[String]]] queue, Hash[Array[Integer], bool] visited, Array[Integer] stack,
      #   Array[String] tokens) -> void
      def enqueue(queue, visited, stack, tokens)
        key = stack.last(COMPARED_STATES)
        return if visited[key] || queue.length >= MAX_STACKS

        visited[key] = true
        queue << [stack, tokens]
      end

      # @rbs () -> Array[IR::GrammarSymbol]
      def terminals
        @terminals ||= @grammar.terminals.reject { |symbol| symbol.reserved && symbol.name != "$eof" }
      end

      # The stack after the shift of the token, a production that repeats forever, or nil without a shift.
      # @rbs (Array[Integer] initial, Integer token) -> (Array[Integer] | IR::Production)?
      def read(initial, token)
        stack = initial.dup
        floor = stack.length - 1
        visited = {} #: Hash[Array[Integer], bool]
        loop do
          action = action_for(stack.last, token)
          if action[:type] == :shift
            shift = action #: IR::shift_action
            return stack << shift[:state]
          end
          return unless action[:type] == :reduce

          reduce = action #: IR::reduce_action
          production = @grammar.productions.fetch(reduce[:production])
          return if production.rhs.length >= stack.length

          stack.pop(production.rhs.length)
          floor = [floor, stack.length].min
          target = @automaton.states.fetch(stack.last).gotos[production.lhs]
          return unless target

          # The states above the floor were on top for this token, so the same reductions follow again.
          repeated = stack.drop(floor).include?(target)
          stack << target
          return production if repeated || visited[stack]

          visited[stack.dup] = true
        end
      end

      # @rbs (Integer state_id, Integer token) -> IR::parser_action
      def action_for(state_id, token)
        return @eager.fetch(state_id) if @eager.key?(state_id)

        state = @automaton.states.fetch(state_id)
        state.actions[token] || state.default_action || { type: :error }
      end

      # Whether some state repeats reductions, reachable or not. This is much cheaper than the search for an input.
      # @rbs () -> bool
      def suspicious?
        cyclic = cyclic_nonterminals
        @automaton.states.any? do |state|
          starts = state.gotos.slice(*cyclic).values.map { |target| [state.id, target] }
          starts << [state.id] if empty_reduction?(state)
          starts.any? { |stack| terminals.any? { |terminal| read(stack, terminal.id).is_a?(IR::Production) } }
        end
      end

      # @rbs (IR::AutomatonState state) -> bool
      def empty_reduction?(state)
        [state.default_action, *state.actions.values].any? do |action|
          next false unless action && action[:type] == :reduce

          reduce = action #: IR::reduce_action
          @grammar.productions.fetch(reduce[:production]).rhs.empty?
        end
      end

      # The nonterminals that derive themselves with only empty symbols around them.
      # @rbs () -> Array[Integer]
      def cyclic_nonterminals
        edges = Hash.new { |hash, key| hash[key] = [] } #: Hash[Integer, Array[Integer]]
        @grammar.productions.each do |production|
          filled = production.rhs.reject { |id| nullable?(id) }
          edges[production.lhs].concat(filled.empty? ? production.rhs : filled) if filled.length < 2
        end
        edges.keys.select { |id| reaches?(edges, id, id) }
      end

      # @rbs (Hash[Integer, Array[Integer]] edges, Integer from, Integer to) -> bool
      def reaches?(edges, from, to)
        pending = edges.fetch(from, []).dup
        seen = {} #: Hash[Integer, bool]
        while (current = pending.pop)
          return true if current == to
          next if seen[current]

          seen[current] = true
          pending.concat(edges.fetch(current, []))
        end
        false
      end

      # @rbs (Integer id) -> bool
      def nullable?(id)
        @sets ||= Analysis::Sets.new(@grammar)
        symbol = @grammar.symbol_by_id(id)
        !symbol.nil? && symbol.nonterminal? && @sets.nullable?(symbol)
      end
    end
  end
end
