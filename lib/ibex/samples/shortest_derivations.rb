# frozen_string_literal: true
# rbs_inline: enabled

module Ibex
  class Samples
    # Finds how few tokens and how little height the derivations of a grammar need.
    class ShortestDerivations
      # A rank holds a token count in the high bits and a derivation height in the low bits. The height decides a tie.
      HEIGHT_BITS = 32 #: Integer
      TOKEN_RANK = 1 << HEIGHT_BITS #: Integer
      private_constant :HEIGHT_BITS, :TOKEN_RANK

      # @rbs @grammar: IR::Grammar
      # @rbs @ranks: Hash[Integer, Integer?]
      # @rbs @production_ranks: Hash[Integer, Integer?]
      # @rbs @heights: Hash[Integer, Integer?]
      # @rbs @lowest_tokens: Hash[Integer, Integer?]

      # @rbs (IR::Grammar grammar) -> void
      def initialize(grammar)
        @grammar = grammar
        @ranks = minimum_values(TOKEN_RANK) { |children| rank_of(children) }
        @production_ranks = grammar.productions.to_h { |production| [production.id, compute_rank(production)] }
        @heights = minimum_values(0) { |children| (children.max || 0) + 1 }
        @lowest_tokens = tokens_of_lowest_derivations
      end

      # The fewest tokens of a symbol, or nil if it derives no sentence.
      # @rbs (Integer symbol_id) -> Integer?
      def tokens(symbol_id)
        rank = @ranks.fetch(symbol_id, nil)
        rank && (rank >> HEIGHT_BITS)
      end

      # The rank of a production, or nil if it derives no sentence.
      # @rbs (IR::Production production) -> Integer?
      def rank(production) = @production_ranks.fetch(production.id)

      # @rbs (IR::Production production) -> Integer?
      def production_tokens(production)
        rank = rank(production)
        rank && (rank >> HEIGHT_BITS)
      end

      # The productions of the lowest derivations that fit the budget, or the one with the fewest tokens. Both ways end.
      # @rbs (Array[IR::Production] candidates, Integer budget) -> Array[IR::Production]
      def finishing(candidates, budget)
        lowest = candidates.select do |production|
          tokens = lowest?(production) && child_values(production, @lowest_tokens)&.sum
          tokens && tokens <= budget
        end
        lowest.empty? ? candidates.min_by(1) { |production| rank(production) || 0 } : lowest
      end

      private

      # @rbs (IR::Production production) -> Integer?
      def compute_rank(production)
        children = child_values(production, @ranks)
        children && rank_of(children)
      end

      # @rbs (Array[Integer] children) -> Integer
      def rank_of(children)
        height = children.map { |rank| rank & (TOKEN_RANK - 1) }.max || 0
        (children.sum { |rank| rank >> HEIGHT_BITS } << HEIGHT_BITS) + height + 1
      end

      # @rbs (IR::Production production) -> bool
      def lowest?(production)
        children = child_values(production, @heights)
        !children.nil? && (children.max || 0) + 1 == @heights[production.lhs]
      end

      # Children of a lowest production are lower than it, so this order knows them first.
      # @rbs () -> Hash[Integer, Integer?]
      def tokens_of_lowest_derivations
        values = @grammar.terminals.to_h { |symbol| [symbol.id, 1] } #: Hash[Integer, Integer?]
        lowest = @grammar.productions.select { |production| lowest?(production) }
        lowest.sort_by { |production| @heights.fetch(production.lhs) || 0 }.each do |production|
          tokens = child_values(production, values)&.sum
          values[production.lhs] = [values[production.lhs], tokens].compact.min
        end
        values
      end

      # @rbs (IR::Production production, Hash[Integer, Integer?] values) -> Array[Integer]?
      def child_values(production, values)
        children = production.rhs.map { |symbol_id| values[symbol_id] }
        children.compact if children.all?
      end

      # @rbs (Integer terminal_value) { (Array[Integer]) -> Integer } -> Hash[Integer, Integer?]
      def minimum_values(terminal_value)
        values = @grammar.symbols.to_h { |symbol| [symbol.id, nil] } #: Hash[Integer, Integer?]
        dependents = {} #: Hash[Integer, Array[IR::Production]]
        queue = seed_terminal_values(values, terminal_value)

        @grammar.productions.each do |production|
          update_minimum(values, queue, production.lhs, yield([])) if production.rhs.empty?
          production.rhs.uniq.each { |symbol_id| (dependents[symbol_id] ||= []) << production }
        end

        index = 0
        while index < queue.length
          dependents.fetch(queue.fetch(index), []).each do |production|
            children = child_values(production, values)
            update_minimum(values, queue, production.lhs, yield(children)) if children
          end
          index += 1
        end
        values
      end

      # @rbs (Hash[Integer, Integer?] values, Integer terminal_value) -> Array[Integer]
      def seed_terminal_values(values, terminal_value)
        @grammar.symbols.filter_map do |symbol|
          next unless symbol.terminal? && !symbol.reserved

          values[symbol.id] = terminal_value
          symbol.id
        end
      end

      # @rbs (Hash[Integer, Integer?] values, Array[Integer] queue, Integer symbol_id, Integer candidate) -> void
      def update_minimum(values, queue, symbol_id, candidate)
        current = values.fetch(symbol_id)
        return if current && current <= candidate

        values[symbol_id] = candidate
        queue << symbol_id
      end
    end
  end
end
