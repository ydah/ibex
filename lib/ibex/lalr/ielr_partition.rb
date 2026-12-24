# frozen_string_literal: true
# rbs_inline: enabled

module Ibex
  module LALR
    # Deterministically merges compatible canonical LR(1) states and splits
    # partitions until their outgoing transitions are congruent.
    class IELRPartition
      # @rbs @grammar: IR::Grammar
      # @rbs @collection: CanonicalCollection
      # @rbs @initial_partition_count: Integer?
      # @rbs @final_partition_count: Integer?
      # @rbs @profile: bool

      attr_reader :initial_partition_count #: Integer?
      attr_reader :final_partition_count #: Integer?

      # @rbs (IR::Grammar grammar, CanonicalCollection collection, ?profile: bool) -> void
      def initialize(grammar, collection, profile: false)
        @grammar = grammar
        @collection = collection
        @initial_partition_count = nil
        @final_partition_count = nil
        @profile = profile
      end

      # @rbs () -> Array[state_partition]
      def build
        partitions = initial_partitions
        @initial_partition_count = partitions.length if @profile
        partitions = refine_transitions(partitions)
        @final_partition_count = partitions.length if @profile
        partitions
      end

      private

      # @rbs () -> Array[state_partition]
      def initial_partitions
        @collection.members_by_core.each_with_index.flat_map do |members, core_id|
          compatible_partitions(@collection.cores.fetch(core_id), members)
        end
      end

      # Partitions only grow, so states with equal reductions always join the same one.
      # @rbs (CanonicalCollection::Core core, Array[Integer] members) -> Array[state_partition]
      def compatible_partitions(core, members)
        shifted = core.shifts.sum { |symbol_id, _core, _items| terminal?(symbol_id) ? 1 << symbol_id : 0 }
        merged = [] #: Array[Array[Integer]]
        known = {} #: Hash[Array[Integer], Integer]
        members.group_by do |state_id|
          bits = @collection.lookaheads(state_id)
          reductions = core.completed.map { |index| bits.fetch(index) }
          known[reductions] ||= join(merged, reductions, shifted)
        end.values
      end

      # @rbs (Array[Array[Integer]] merged, Array[Integer] reductions, Integer shifted) -> Integer
      def join(merged, reductions, shifted)
        index = merged.index { |candidate| compatible?(candidate, reductions, shifted) }
        if index
          merged[index] = merged.fetch(index).each_with_index.map { |bits, item| bits | reductions.fetch(item) }
          return index
        end

        merged << reductions
        merged.length - 1
      end

      # A canonical member may gain an action only where it previously had no
      # action. Tokens that act in both must have the same reductions.
      # @rbs (Array[Integer] left, Array[Integer] right, Integer shifted) -> bool
      def compatible?(left, right, shifted)
        common = left.reduce(shifted, :|) & right.reduce(shifted, :|)
        left.each_with_index.all? { |bits, index| (bits ^ right.fetch(index)).nobits?(common) }
      end

      # Each round separates members whose targets were separated in the round before.
      # @rbs (Array[state_partition] partitions) -> Array[state_partition]
      def refine_transitions(partitions)
        partitions = partitions.dup
        indexes = [] #: Array[Integer]
        partitions.each_with_index { |members, id| members.each { |state_id| indexes[state_id] = id } }
        order = partitions.each_index.to_a
        separated = partitions.map { |members| core_id(members) }.tally.select { |_core, count| count > 1 }.keys
        until separated.empty?
          splits = split_partitions(partitions, indexes, separated.to_h { |core| [core, true] })
          separated = splits.keys.map { |id| core_id(partitions.fetch(id)) }
          order = order.flat_map { |id| [id, *renumber(partitions, indexes, id, splits[id])] }
        end
        order.map { |id| partitions.fetch(id) }
      end

      # @rbs (Array[state_partition] partitions, Array[Integer] indexes, Hash[Integer, bool] separated) ->
      #   Hash[Integer, Array[state_partition]]
      def split_partitions(partitions, indexes, separated)
        splits = {} #: Hash[Integer, Array[state_partition]]
        partitions.each_with_index do |members, id|
          next if members.one?

          shifts = @collection.core(members.fetch(0)).shifts
          positions = shifts.each_index.select { |position| separated[shifts.fetch(position)[1]] }
          next if positions.empty?

          groups = members.group_by do |state_id|
            targets = @collection.targets.fetch(state_id)
            positions.map { |position| indexes.fetch(targets.fetch(position)) }
          end
          splits[id] = groups.values if groups.length > 1
        end
        splits
      end

      # The first group keeps the index of the partition. Returns the indexes of the others.
      # @rbs (Array[state_partition] partitions, Array[Integer] indexes, Integer id,
      #   Array[state_partition]? groups) -> Array[Integer]
      def renumber(partitions, indexes, id, groups)
        return [] unless groups

        partitions[id] = groups.fetch(0)
        groups.drop(1).map do |members|
          members.each { |state_id| indexes[state_id] = partitions.length }
          partitions << members
          partitions.length - 1
        end
      end

      # @rbs (state_partition members) -> Integer
      def core_id(members) = @collection.core_ids.fetch(members.fetch(0))

      # @rbs (Integer symbol_id) -> bool
      def terminal?(symbol_id) = @grammar.symbol_by_id(symbol_id)&.terminal? || false
    end
  end
end
