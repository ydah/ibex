# frozen_string_literal: true

module Ibex
  module LALR
    # Produces shortest-path conflict witnesses using Automaton IR only.
    class Counterexample
      DEFAULT_MAX_TOKENS = ConflictSearch::DEFAULT_MAX_TOKENS #: Integer
      DEFAULT_MAX_CONFIGURATIONS = ConflictSearch::DEFAULT_MAX_CONFIGURATIONS #: Integer

      # @rbs (IR::Automaton automaton, ?max_tokens: Integer, ?max_configurations: Integer) -> void
      def initialize(automaton, max_tokens: DEFAULT_MAX_TOKENS, max_configurations: DEFAULT_MAX_CONFIGURATIONS)
        ConflictSearchLimits.validate!(max_tokens: max_tokens, max_configurations: max_configurations)
        @automaton = automaton
        @grammar = automaton.grammar
        @max_tokens = max_tokens
        @max_configurations = max_configurations
        @prefix_spaces = {} #: Hash[[Array[Integer], bool], ConflictSearch::PrefixSpace]
        @conflict_paths = ConflictPaths.new(automaton, max_nodes: max_configurations)
      end

      # @rbs () -> Array[search_counterexample]
      def all
        @automaton.states.flat_map do |state|
          state.conflicts.map { |conflict| build_example(state, conflict) }
        end
      end

      # @rbs (Integer state_id, Integer conflict_index) -> search_counterexample
      def for_conflict(state_id, conflict_index)
        state = @automaton.states.find { |candidate| candidate.id == state_id }
        raise ArgumentError, "unknown automaton state #{state_id}" unless state

        unless conflict_index.is_a?(Integer) && conflict_index >= 0 && conflict_index < state.conflicts.length
          raise ArgumentError, "conflict index #{conflict_index.inspect} is invalid for automaton state #{state_id}"
        end

        conflict = state.conflicts.fetch(conflict_index)
        build_example(state, conflict)
      end

      private

      # @rbs (IR::AutomatonState state, IR::conflict conflict) -> search_counterexample
      def build_example(state, conflict)
        outcome = ConflictSearch.new(
          @automaton, state, conflict, max_tokens: @max_tokens, max_configurations: @max_configurations,
                                       prefix_spaces: @prefix_spaces
        ).call
        result = outcome[:result]
        return unifying_example(state, conflict, outcome, result) if outcome[:status] == :found && result

        reachability_example(state, conflict, outcome)
      end

      # @rbs (IR::AutomatonState state, IR::conflict conflict, search_outcome outcome,
      #   search_result result) -> search_counterexample
      def unifying_example(state, conflict, outcome, result)
        { state: state.id, type: conflict[:type], symbol_path: Array.new(0),
          sentence: names(result[:sentence_ids]), lookahead_index: result[:lookahead_index], unifying: true,
          inconclusive: false, search: outcome, interpretations: result[:interpretations] }
      end

      # @rbs (IR::AutomatonState state, IR::conflict conflict, search_outcome outcome) -> search_counterexample
      def reachability_example(state, conflict, outcome)
        path = shortest_state_path(state.id, conflict)
        lookahead = @grammar.symbol(conflict[:symbol])
        @shortest_yields ||= compute_shortest_yields
        terminal_ids = path.flat_map { |symbol_id| @shortest_yields[symbol_id] || [] }
        terminal_ids << lookahead.id if lookahead
        { state: state.id, type: conflict[:type], symbol_path: names(path), sentence: names(terminal_ids),
          lookahead_index: terminal_ids.length - 1, unifying: false,
          inconclusive: outcome[:status] == :exhausted, search: outcome, interpretations: interpretations(conflict) }
      end

      # @rbs (Integer target, IR::conflict conflict) -> Array[Integer]
      def shortest_state_path(target, conflict)
        entries = conflict[:entries] || [@grammar.start]
        initials = entries.map { |entry| @automaton.entry_states.fetch(entry) }
        conflict_path = initials.lazy.filter_map { |initial| @conflict_paths.find(initial, target, conflict) }.first
        return conflict_path if conflict_path

        initial = initials.fetch(0)
        queue = [[initial, Array.new(0)]] #: Array[[Integer, Array[Integer]]]
        visited = { initial => true }
        until queue.empty?
          state_id, path = queue.shift
          return path if state_id == target

          @automaton.states.fetch(state_id).transitions.sort.each do |symbol_id, next_state|
            next if visited[next_state]

            visited[next_state] = true
            queue << [next_state, path + [symbol_id]]
          end
        end
        []
      end

      # @rbs () -> Hash[Integer, Array[Integer]]
      def compute_shortest_yields
        yields = @grammar.terminals.to_h { |terminal| [terminal.id, [terminal.id]] }
        loop do
          changed = false
          @grammar.productions.each do |production|
            next unless production.rhs.all? { |id| yields.key?(id) }

            candidate = production.rhs.flat_map { |id| yields.fetch(id) }
            next unless better_yield?(candidate, yields[production.lhs])

            yields[production.lhs] = candidate
            changed = true
          end
          return yields unless changed
        end
      end

      # @rbs (Array[Integer] candidate, Array[Integer]? current) -> bool
      def better_yield?(candidate, current)
        return true unless current
        return candidate.length < current.length if candidate.length != current.length

        comparison = names(candidate) <=> names(current)
        comparison ? comparison.negative? : false
      end

      # @rbs (IR::conflict conflict) -> Array[IR::interpretation]
      def interpretations(conflict)
        case conflict[:type]
        when :shift_reduce
          shift_reduce = conflict #: IR::shift_reduce_conflict
          [shift_interpretation(shift_reduce), reduce_interpretation(shift_reduce[:reduce])]
        when :reduce_reduce
          reduce_reduce = conflict #: IR::reduce_reduce_conflict
          reduce_reduce[:reductions].map { |production_id| reduce_interpretation(production_id) }
        else []
        end
      end

      # The compact counterexample tree intentionally uses a lightweight shape
      # whose children are symbol names rather than recursively expanded nodes.
      # @rbs (IR::shift_reduce_conflict conflict) -> untyped
      def shift_interpretation(conflict)
        kind = ConflictResolver.shift_action(conflict)[:type]
        { kind: kind, state: conflict[:shift_to], tree: { token: conflict[:symbol] } }
      end

      # @rbs (Integer production_id) -> untyped
      def reduce_interpretation(production_id)
        production = @grammar.productions.fetch(production_id)
        lhs = symbol_name(production.lhs)
        rhs = names(production.rhs)
        { kind: :reduce, production: production_id, tree: { symbol: lhs, children: rhs } }
      end

      # @rbs (Array[Integer] symbol_ids) -> Array[String]
      def names(symbol_ids)
        symbol_ids.map { |id| symbol_name(id) }
      end

      # @rbs (Integer id) -> String
      def symbol_name(id)
        symbol = @grammar.symbol_by_id(id) || raise(Ibex::Error, "missing grammar symbol id #{id}")
        symbol.name
      end
    end
  end
end
