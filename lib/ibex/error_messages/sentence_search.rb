# frozen_string_literal: true

require_relative "../lalr/conflict_search_limits"
require_relative "../lalr/eager_reductions"
require_relative "parser_stacks"
require_relative "reachable_errors"

module Ibex
  module ErrorMessages
    # Finds deterministic shortest token sentences that reach each syntax
    # error state without running semantic actions.
    class SentenceSearch
      DEFAULT_MAX_TOKENS = LALR::ConflictSearchLimits::DEFAULT_MAX_TOKENS #: Integer
      DEFAULT_MAX_CONFIGURATIONS = LALR::ConflictSearchLimits::DEFAULT_MAX_CONFIGURATIONS #: Integer

      Witness = Struct.new(
        :entry, #: String
        :tokens, #: Array[String]
        :state, #: Integer
        keyword_init: true
      )

      # @rbs @automaton: IR::Automaton
      # @rbs @grammar: IR::Grammar
      # @rbs @max_tokens: Integer
      # @rbs @max_configurations: Integer
      # @rbs @candidates: Array[IR::GrammarSymbol]
      # @rbs @explored: Integer
      # @rbs @targets: Array[Integer]?
      # @rbs @eager_reductions: Hash[Integer, IR::reduce_action]
      # @rbs @stacks: ParserStacks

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
        @stacks = ParserStacks.new(
          automaton, terminals: @candidates.map(&:id), eager_reductions: @eager_reductions
        )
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

        stack = @stacks.bottom(initial)
        tokens.each_with_index do |name, index|
          result = result_of(stack, name)
          return (result if result.is_a?(Integer)) if index == tokens.length - 1
          return nil unless result.is_a?(ParserStacks::Stack)

          stack = result
        end
        nil
      end

      private

      # @rbs (ParserStacks::Stack stack, String name) -> (ParserStacks::Stack | Integer | nil)
      def result_of(stack, name)
        candidate = @candidates.index { |symbol| symbol.name == name }
        @stacks.outcomes(stack).find { |_, group| group.include?(candidate) }&.first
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
        initial = @stacks.bottom(initial_state)
        queue = [[initial, Array.new(0)]] #: Array[[ParserStacks::Stack, Array[String]]]
        visited = {} #: Hash[ParserStacks::Stack | Array[Integer], bool]
        visited[initial] = true
        until queue.empty? || witnesses.length == targets.length || @explored >= @max_configurations
          stack, prefix = queue.shift
          @explored += 1
          outcomes = @stacks.outcomes(stack)
          collect_errors(entry, outcomes, prefix, witnesses)
          enqueue_shifts(queue, visited, outcomes, prefix, depth) if prefix.length < @max_tokens - 1
        end
      end

      # @rbs (String entry, Array[ParserStacks::outcome] outcomes, Array[String] prefix,
      #   Hash[Integer, Witness] witnesses) -> void
      def collect_errors(entry, outcomes, prefix, witnesses)
        found = {} #: Hash[Integer, Integer]
        outcomes.each do |state, group|
          next if !state.is_a?(Integer) || witnesses[state]

          found[state] = [found[state], group.first].compact.min
        end
        found.each do |state, index|
          tokens = [*prefix, @candidates.fetch(index).name].freeze
          witnesses[state] = Witness.new(entry: entry, tokens: tokens, state: state).freeze
        end
      end

      # @rbs (Array[[ParserStacks::Stack, Array[String]]] queue,
      #   Hash[ParserStacks::Stack | Array[Integer], bool] visited, Array[ParserStacks::outcome] outcomes,
      #   Array[String] prefix, Integer? depth) -> void
      def enqueue_shifts(queue, visited, outcomes, prefix, depth)
        outcomes.sort_by { |_, group| group.fetch(0) }.each do |shifted, group|
          next unless shifted.is_a?(ParserStacks::Stack)

          symbol = @candidates.fetch(group.first)
          next if symbol.id.zero?

          key = depth && shifted.height > depth ? shifted.top(depth) : shifted
          next if visited[key]

          visited[key] = true
          queue << [shifted, [*prefix, symbol.name]]
        end
      end
    end
  end
end
