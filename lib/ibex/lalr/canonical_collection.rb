# frozen_string_literal: true
# rbs_inline: enabled

module Ibex
  module LALR
    # The canonical LR(1) collection. States with the same LR(0) items share one Core, and a state adds
    # only the lookahead bit sets of its kernel, because they determine all its other lookaheads.
    class CanonicalCollection
      EMPTY_ITEMS = Array.new(0).freeze #: Array[item_core]
      private_constant :EMPTY_ITEMS

      # The LR(0) items shared by states, with the kernel first.
      class Core
        attr_reader :items #: Array[item_core]
        attr_reader :shifts #: Array[[Integer, Integer, Array[Integer]]]
        attr_reader :completed #: Array[Integer]

        # @rbs (items: Array[item_core], generated: Array[Integer], inherited: Array[Array[Integer]],
        #   shifts: Array[[Integer, Integer, Array[Integer]]], completed: Array[Integer]) -> void
        def initialize(items:, generated:, inherited:, shifts:, completed:)
          @items = items
          @generated = generated
          @inherited = inherited
          @shifts = shifts
          @completed = completed
          freeze
        end

        # @rbs (Array[Integer] kernel) -> Array[Integer]
        def lookaheads(kernel)
          @generated.each_with_index.map do |bits, index|
            @inherited.fetch(index).each { |kernel_index| bits |= kernel.fetch(kernel_index) }
            bits
          end
        end
      end

      attr_reader :cores #: Array[Core]
      attr_reader :core_ids #: Array[Integer]
      attr_reader :targets #: Array[Array[Integer]]

      # @rbs @grammar: IR::Grammar
      # @rbs @sets: Analysis::Sets
      # @rbs @expanded: Hash[Integer?, Array[item_core]]
      # @rbs @kernel_items: Array[Array[item_core]]
      # @rbs @kernel_ids: Hash[Array[item_core], Integer]
      # @rbs @kernels: Array[Array[Integer]]

      # @rbs (IR::Grammar grammar, Analysis::Sets sets, starts: Array[Integer]) -> void
      def initialize(grammar, sets, starts:)
        @grammar = grammar
        @sets = sets
        @expanded = grammar.productions.group_by(&:lhs).transform_values do |productions|
          productions.map do |production|
            [production.id, 0].freeze #: item_core
          end
        end
        @cores = []
        @kernel_items = []
        @kernel_ids = {}
        @core_ids = []
        @kernels = []
        @targets = []
        starts.each do |production_id|
          item = [production_id, 0].freeze #: item_core
          add_state(kernel_id([item]), [1])
        end
        collect
      end

      # @rbs () -> Integer
      def length = @core_ids.length

      # @rbs (Integer state_id) -> Core
      def core(state_id) = @cores.fetch(@core_ids.fetch(state_id))

      # The lookahead bits of each item in `core(state_id).items`.
      # @rbs (Integer state_id) -> Array[Integer]
      def lookaheads(state_id) = core(state_id).lookaheads(@kernels.fetch(state_id))

      # The lookahead bits of each item of states that have the same core.
      # @rbs (Array[Integer] state_ids) -> Array[Integer]
      def joined_lookaheads(state_ids)
        first, *others = state_ids.map { |state_id| lookaheads(state_id) }
        others.reduce(first || []) { |left, right| left.each_with_index.map { |bits, item| bits | right.fetch(item) } }
      end

      # @rbs (Integer state_id) -> Hash[Integer, Integer]
      def transitions(state_id)
        targets = @targets.fetch(state_id)
        core(state_id).shifts.each_with_index.to_h do |(symbol_id, _core, _items), index|
          [symbol_id, targets.fetch(index)]
        end
      end

      # @rbs () -> Array[Array[Integer]]
      def members_by_core
        @core_ids.each_index.group_by { |state_id| @core_ids.fetch(state_id) }.values
      end

      # @rbs () -> Integer
      def item_count
        @core_ids.each_index.sum { |state_id| lookaheads(state_id).sum { |bits| bits.to_s(2).count("1") } }
      end

      private

      # Cores and states are both numbered in the order in which symbol-sorted transitions first reach them.
      # @rbs () -> void
      def collect
        known = [] #: Array[Hash[Array[Integer], Integer]]
        cursor = 0
        while cursor < @core_ids.length
          core_id = @core_ids.fetch(cursor)
          core = @cores[core_id] ||= build_core(@kernel_items.fetch(core_id))
          bits = core.lookaheads(@kernels.fetch(cursor))
          @targets << core.shifts.map do |_symbol_id, target_core, items|
            kernel = items.map { |index| bits.fetch(index) }
            (known[target_core] ||= {})[kernel] ||= add_state(target_core, kernel)
          end
          cursor += 1
        end
      end

      # @rbs (Integer core_id, Array[Integer] kernel) -> Integer
      def add_state(core_id, kernel)
        @core_ids << core_id
        @kernels << kernel.freeze
        @core_ids.length - 1
      end

      # @rbs (Array[item_core] items) -> Integer
      def kernel_id(items)
        @kernel_ids[items] ||= begin
          @kernel_items << items.freeze
          @kernel_items.length - 1
        end
      end

      # @rbs (Array[item_core] kernel) -> Core
      def build_core(kernel)
        generated = kernel.to_h { |item| [item, 0] }
        inherited = kernel.each_with_index.to_h { |item, index| [item, 1 << index] }
        close(generated, inherited)
        items = generated.keys.freeze
        Core.new(
          items: items, generated: generated.values.freeze,
          inherited: inherited.values.map { |bits| kernel.each_index.select { |index| bits[index] == 1 } }.freeze,
          shifts: shifts(items), completed: items.each_index.select { |index| next_symbol(items.fetch(index)).nil? }
        )
      end

      # Adds the items that the kernel expands to, with the lookahead bits that they always have and the
      # bits of the kernel items whose lookaheads they inherit.
      # @rbs (Hash[item_core, Integer] generated, Hash[item_core, Integer] inherited) -> void
      def close(generated, inherited)
        queue = generated.keys
        until queue.empty?
          item = queue.shift #: item_core
          expanded, bits, nullable = expansion(item)
          bits |= generated.fetch(item) if nullable
          sources = nullable ? inherited.fetch(item) : 0
          expanded.each do |target|
            # An item without a possible lookahead belongs to no LR(1) state.
            next if generated.fetch(target, 0).allbits?(bits) && inherited.fetch(target, 0).allbits?(sources)

            generated[target] = generated.fetch(target, 0) | bits
            inherited[target] = inherited.fetch(target, 0) | sources
            queue << target
          end
        end
      end

      # @rbs (Array[item_core] items) -> Array[[Integer, Integer, Array[Integer]]]
      def shifts(items)
        sources = {} #: Hash[Integer, Array[Integer]]
        items.each_with_index do |item, index|
          symbol_id = next_symbol(item)
          (sources[symbol_id] ||= []) << index if symbol_id
        end
        sources.keys.sort.map do |symbol_id|
          indexes = sources.fetch(symbol_id).sort_by { |index| items.fetch(index) }
          kernel = indexes.map do |index|
            production_id, dot = items.fetch(index)
            [production_id, dot + 1].freeze #: item_core
          end
          [symbol_id, kernel_id(kernel), indexes]
        end
      end

      # The items that an item expands to, and the lookaheads that the rest of the item gives them.
      # @rbs (item_core item) -> [Array[item_core], Integer, bool]
      def expansion(item)
        production_id, dot = item
        suffix = rhs_for(production_id).drop(dot + 1)
        [@expanded.fetch(next_symbol(item), EMPTY_ITEMS), @sets.first_of_sequence(suffix),
         @sets.sequence_nullable?(suffix)]
      end

      # @rbs (item_core item) -> Integer?
      def next_symbol(item)
        production_id, dot = item
        rhs_for(production_id)[dot]
      end

      # @rbs (Integer production_id) -> Array[Integer]
      def rhs_for(production_id)
        return @grammar.productions.fetch(production_id).rhs unless production_id.negative?

        name = @grammar.starts.fetch(-production_id - 1)
        start = @grammar.symbol(name) || raise(Ibex::Error, "missing start symbol #{name}")
        [start.id]
      end
    end
  end
end
