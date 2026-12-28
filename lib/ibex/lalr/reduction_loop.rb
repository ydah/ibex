# frozen_string_literal: true
# rbs_inline: enabled

require_relative "reduction_loop_stack"

module Ibex
  module LALR
    # Finds a short input on which the parser repeats reductions forever and never reads the next token.
    # Follows the runtime through error recovery too, for a handler that returns from on_error.
    class ReductionLoop
      MAX_STACKS = 5_000 #: Integer
      # Stacks that agree on this many top states are searched once.
      COMPARED_STATES = 4 #: Integer
      # A lexer can return a token that the grammar does not have.
      UNKNOWN_TOKEN = [-1, "(unknown token)"].freeze #: [Integer, String]
      # @rbs @automaton: IR::Automaton
      # @rbs @grammar: IR::Grammar

      # @rbs (IR::Automaton automaton) -> void
      def initialize(automaton)
        @automaton = automaton
        @grammar = automaton.grammar
      end

      # @rbs () -> { production: IR::Production, tokens: Array[String] }?
      def call
        return if @automaton.states.all? { |state| state.conflicts.empty? }

        @stack = ReductionLoopStack.new(@automaton) #: ReductionLoopStack
        search if suspicious?
      end

      private

      # @rbs () -> { production: IR::Production, tokens: Array[String] }?
      def search
        queue = [] #: Array[[Array[Integer], Integer, Array[String]]]
        visited = {} #: Hash[[Integer, Array[Integer]], bool]
        @automaton.entry_states.each_value { |state| enqueue(queue, visited, [[state], 0], []) }
        queue.each do |stack, shifts, prefix|
          terminals.each do |id, name|
            tokens = prefix + [name]
            production = repeated do
              following = @stack.follow(stack.dup, id, shifts)
              enqueue(queue, visited, following, tokens) if following
            end
            return { production: production, tokens: tokens } if production
          end
        end
        nil
      end

      # The production that the parser repeats forever in the block.
      # @rbs () { () -> void } -> IR::Production?
      def repeated
        catch(:repeated) do
          yield
          nil
        end
      end

      # @rbs (Array[[Array[Integer], Integer, Array[String]]] queue, Hash[[Integer, Array[Integer]], bool] visited,
      #   [Array[Integer], Integer] following, Array[String] tokens) -> void
      def enqueue(queue, visited, following, tokens)
        stack, shifts = following
        key = [shifts, stack.last(COMPARED_STATES)] #: [Integer, Array[Integer]]
        return if visited[key] || queue.length >= MAX_STACKS

        visited[key] = true
        queue << [stack, shifts, tokens]
      end

      # @rbs () -> Array[[Integer, String]]
      def terminals
        @terminals ||= begin
          known = @grammar.terminals.reject { |symbol| symbol.reserved && symbol.name != "$eof" }
          [*known.map { |symbol| [symbol.id, symbol.name] }, UNKNOWN_TOKEN]
        end
      end

      # Whether some state repeats reductions, reachable or not. This is much cheaper than the search for an input.
      # @rbs () -> bool
      def suspicious?
        cyclic = cyclic_nonterminals
        hidden = hidden_left_recursion?
        return false if cyclic.empty? && !hidden

        @automaton.states.any? do |state|
          starts = state.gotos.slice(*cyclic).values.map { |target| [state.id, target] }
          starts << [state.id] if hidden && empty_reduction?(state)
          starts.any? { |stack| terminals.any? { |id, _name| repeats?(stack, id) } }
        end
      end

      # @rbs (Array[Integer] stack, Integer token) -> boolish
      def repeats?(stack, token)
        repeated { @stack.read(stack.dup, token, :recover) } || repeated { @stack.read(stack.dup, token, :unwind) }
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

      # Whether a rule can start with itself behind symbols that are all empty. Only this lets empty rules pile up.
      # @rbs () -> bool
      def hidden_left_recursion?
        edges = Hash.new { |hash, key| hash[key] = [] } #: Hash[Integer, Array[Integer]]
        hidden = @grammar.productions.flat_map do |production|
          first = production.rhs.index { |id| !nullable?(id) } || production.rhs.length
          edges[production.lhs].concat(production.rhs.take(first + 1))
          production.rhs.take(first + 1).drop(1).map { |id| [production.lhs, id] }
        end #: Array[[Integer, Integer]]
        hidden.uniq.any? { |lhs, id| lhs == id || reaches?(edges, id, lhs) }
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
