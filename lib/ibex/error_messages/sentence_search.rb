# frozen_string_literal: true

require_relative "../lalr/conflict_search_limits"
require_relative "../lalr/eager_reductions"
require_relative "reachable_errors"

module Ibex
  module ErrorMessages
    # Finds deterministic shortest token sentences that reach each syntax
    # error state without running semantic actions.
    class SentenceSearch
      DEFAULT_MAX_TOKENS = LALR::ConflictSearchLimits::DEFAULT_MAX_TOKENS #: Integer
      DEFAULT_MAX_CONFIGURATIONS = LALR::ConflictSearchLimits::DEFAULT_MAX_CONFIGURATIONS #: Integer

      CYCLE_CHECK_REDUCTIONS = 100 #: Integer
      private_constant :CYCLE_CHECK_REDUCTIONS

      Witness = Struct.new(
        :entry, #: String
        :tokens, #: Array[String]
        :state, #: Integer
        keyword_init: true
      )

      # @rbs!
      #   type step = [IR::GrammarSymbol, Symbol, Array[Integer] | Integer | nil]
      #   type action_groups = Array[[IR::parser_action?, Array[Integer]]]

      # @rbs @automaton: IR::Automaton
      # @rbs @grammar: IR::Grammar
      # @rbs @max_tokens: Integer
      # @rbs @max_configurations: Integer
      # @rbs @candidates: Array[IR::GrammarSymbol]
      # @rbs @explored: Integer
      # @rbs @targets: Array[Integer]?
      # @rbs @eager_reductions: Hash[Integer, IR::reduce_action]
      # @rbs @candidate_indices: Array[Integer]
      # @rbs @action_groups: Hash[Integer, Hash[Array[Integer], action_groups]]

      # @rbs (IR::Automaton automaton, ?max_tokens: Integer, ?max_configurations: Integer) -> void
      def initialize(automaton, max_tokens: DEFAULT_MAX_TOKENS,
                     max_configurations: DEFAULT_MAX_CONFIGURATIONS)
        LALR::ConflictSearchLimits.validate!(
          max_tokens: max_tokens, max_configurations: max_configurations
        )
        @automaton = automaton
        @grammar = automaton.grammar
        @max_tokens = max_tokens
        @max_configurations = max_configurations
        @candidates = grammar_terminals
        @explored = 0
        @eager_reductions = LALR::EagerReductions.select(automaton)
        @candidate_indices = @candidates.each_index.to_a
        @action_groups = {}
      end

      # Search every stack first, which gives shortest sentences. If that spends the budget, search again while treating
      # stacks with the same top states as one, which reaches further but may not give the shortest sentence.
      # @rbs () -> Hash[Integer, Witness]
      def all
        witnesses = {} #: Hash[Integer, Witness]
        search_entries(witnesses, nil)
        if @explored >= @max_configurations
          @explored = 0
          (2..@max_tokens).each { |depth| search_entries(witnesses, depth) }
        end
        witnesses.sort.to_h.freeze
      end

      # Error states that may be reachable, including any that `all` finds no sentence for.
      # @rbs () -> Array[Integer]
      def targets
        @targets ||= ReachableErrors.new(
          @automaton, eager_reductions: @eager_reductions, terminals: @candidates.map(&:id)
        ).states.freeze
      end

      # @rbs (Array[String] tokens, ?entry: String?) -> Integer?
      def state_for(tokens, entry: nil)
        return nil if tokens.empty?

        start = entry || @grammar.start
        initial = @automaton.entry_states[start]
        return nil unless initial

        states = [initial]
        tokens.each_with_index do |name, index|
          status, value = consume_sentence_token(states, name, index == tokens.length - 1)
          return value if status == :error && value.is_a?(Integer)
          return nil unless status == :continue && value.is_a?(Array)

          states = value
        end
        nil
      end

      private

      # @rbs (Array[Integer] states, String name, bool final) ->
      #   [Symbol, Array[Integer] | Integer | nil]
      def consume_sentence_token(states, name, final)
        symbol = sentence_symbol(name, final)
        return [:invalid, nil] unless symbol

        status, value = advance(states, symbol.id)
        return [:error, value] if status == :error && final && value.is_a?(Integer)
        return [:continue, value] if status == :shift && value.is_a?(Array)

        [:invalid, nil]
      end

      # @rbs (String name, bool final) -> IR::GrammarSymbol?
      def sentence_symbol(name, final)
        symbol = @grammar.symbol(name)
        return nil unless symbol&.terminal?
        return nil if symbol.name == "error" || (symbol.id.zero? && !final)

        symbol
      end

      # @rbs () -> Array[IR::GrammarSymbol]
      def grammar_terminals
        @grammar.terminals
                .reject { |symbol| symbol.name == "error" }
                .sort_by { |symbol| [symbol.id.zero? ? 1 : 0, symbol.name] }
      end

      # @rbs (Hash[Integer, Witness] witnesses, Integer? depth) -> void
      def search_entries(witnesses, depth)
        @automaton.entry_states.each { |entry, state| search_entry(entry, state, witnesses, depth) }
      end

      # @rbs (String entry, Integer initial_state, Hash[Integer, Witness] witnesses, Integer? depth) -> void
      def search_entry(entry, initial_state, witnesses, depth)
        queue = [[[initial_state], Array.new(0)]] #: Array[[Array[Integer], Array[String]]]
        visited = { [initial_state] => true }
        until queue.empty? || witnesses.length == targets.length || @explored >= @max_configurations
          states, prefix = queue.shift
          @explored += 1
          steps = candidate_steps(states)
          collect_errors(entry, steps, prefix, witnesses)
          enqueue_shifts(queue, visited, steps, prefix, depth) if prefix.length < @max_tokens - 1
        end
      end

      # @rbs (String entry, Array[step] steps, Array[String] prefix, Hash[Integer, Witness] witnesses) -> void
      def collect_errors(entry, steps, prefix, witnesses)
        steps.each do |symbol, status, state|
          next unless status == :error && state.is_a?(Integer)

          witnesses[state] ||= Witness.new(entry: entry, tokens: [*prefix, symbol.name].freeze, state: state).freeze
        end
      end

      # @rbs (Array[[Array[Integer], Array[String]]] queue, Hash[Array[Integer], bool] visited,
      #   Array[step] steps, Array[String] prefix, Integer? depth) -> void
      def enqueue_shifts(queue, visited, steps, prefix, depth)
        steps.each do |symbol, status, shifted|
          next unless status == :shift && shifted.is_a?(Array) && !symbol.id.zero?

          key = depth ? shifted.last(depth) : shifted
          next if visited[key]

          visited[key] = true
          queue << [shifted, [*prefix, symbol.name]]
        end
      end

      # Advance every candidate at once. Candidates that take the same reductions share the work.
      # @rbs (Array[Integer] initial) -> Array[step]
      def candidate_steps(initial)
        steps = [] #: Array[step]
        work = [[initial, @candidate_indices, 0]] #: Array[[Array[Integer], Array[Integer], Integer]]
        while (entry = work.pop)
          states, indices, reductions = entry
          action_groups(states.last, indices).each do |action, group|
            if action && action[:type] == :reduce && reductions < CYCLE_CHECK_REDUCTIONS
              reduce = action #: IR::reduce_action
              reduced = reduce_stack(states, reduce[:production])
              next work << [reduced, group, reductions + 1] if reduced
            end

            status, value = advance(states, @candidates.fetch(group.first).id)
            group.each { |index| steps[index] = [@candidates.fetch(index), status, value] }
          end
        end
        steps
      end

      # @rbs (Integer state_id, Array[Integer] indices) -> action_groups
      def action_groups(state_id, indices)
        by_indices = {} #: Hash[Array[Integer], action_groups]
        groups = (@action_groups[state_id] ||= by_indices.compare_by_identity)
        groups[indices] ||= indices.group_by do |index|
          state = @automaton.states.fetch(state_id)
          @eager_reductions[state_id] || state.actions[@candidates.fetch(index).id] || state.default_action
        end.to_a
      end

      # @rbs (Array[Integer] initial, Integer token_id) -> [Symbol, Array[Integer] | Integer | nil]
      def advance(initial, token_id)
        states = initial
        reductions = 0
        # Pushing more states than exist without reading a token repeats one of them, and then repeats forever.
        height_limit = initial.length + @automaton.states.length
        visited = {} #: Hash[Array[Integer], bool]
        loop do
          # Only a cycle reduces this often, so ordinary steps skip hashing the stack.
          reductions += 1
          return [:invalid, nil] if reductions > CYCLE_CHECK_REDUCTIONS && endless?(states, visited, height_limit)

          state = @automaton.states.fetch(states.last)
          action = @eager_reductions[state.id] || state.actions[token_id] || state.default_action
          return [:error, state.id] if action.nil? || action[:type] == :error

          case action[:type]
          when :shift
            shift = action #: IR::shift_action
            return [:shift, (states + [shift[:state]]).freeze]
          when :reduce
            reduce = action #: IR::reduce_action
            states = reduce_stack(states, reduce[:production])
            return [:invalid, nil] unless states
          else
            return [:invalid, nil]
          end
        end
      end

      # @rbs (Array[Integer] states, Hash[Array[Integer], bool] visited, Integer height_limit) -> bool
      def endless?(states, visited, height_limit)
        return true if visited[states] || states.length > height_limit

        visited[states] = true
        false
      end

      # @rbs (Array[Integer] states, Integer production_id) -> Array[Integer]?
      def reduce_stack(states, production_id)
        production = @grammar.productions.fetch(production_id)
        return nil if production.rhs.length >= states.length

        remaining = states.take(states.length - production.rhs.length)
        target = @automaton.states.fetch(remaining.last).gotos[production.lhs]
        target && (remaining + [target]).freeze
      end
    end
  end
end
