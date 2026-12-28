# frozen_string_literal: true
# rbs_inline: enabled

module Ibex
  module LALR
    # The canonical LR(1) collection. States with the same LR(0) items share one Core, and a state adds
    # only the lookahead bit sets of its kernel, because they determine all its other lookaheads.
    class CanonicalCollection
      # @rbs!
      #   type expansion = [Integer, Integer, bool]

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
      # @rbs @expansions: Hash[Integer, Array[expansion]]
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
        @expansions = {}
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
        items = kernel.dup
        generated = Array.new(kernel.length, 0)
        inherited = kernel.each_index.map { |index| [index] }
        close(kernel).each do |symbol_id, (bits, sources)|
          indexes = kernel.each_index.select { |index| sources[index] == 1 }
          @expanded.fetch(symbol_id).each do |item|
            items << item
            generated << bits
            inherited << indexes
          end
        end
        Core.new(
          items: items.freeze, generated: generated.freeze, inherited: inherited.freeze,
          shifts: shifts(items), completed: items.each_index.select { |index| next_symbol(items.fetch(index)).nil? }
        )
      end

      # The nonterminals that the kernel expands to. All items of one have the same lookaheads: the bits that they
      # always have, and those of the kernel items in the second bit set.
      # @rbs (Array[item_core] kernel) -> Hash[Integer, [Integer, Integer]]
      def close(kernel)
        reached = {} #: Hash[Integer, [Integer, Integer]]
        queue = [] #: Array[Integer]
        kernel.each_with_index { |item, index| reach(reached, queue, expansions([item]), 0, 1 << index) }
        while (symbol_id = queue.shift)
          bits, sources = reached.fetch(symbol_id)
          reach(reached, queue, @expansions[symbol_id] ||= expansions(@expanded.fetch(symbol_id)), bits, sources)
        end
        reached
      end

      # @rbs (Hash[Integer, [Integer, Integer]] reached, Array[Integer] queue, Array[expansion] expansions,
      #   Integer bits, Integer sources) -> void
      def reach(reached, queue, expansions, bits, sources)
        expansions.each do |target, first, nullable|
          known_bits, known_sources = reached[target] || [0, 0]
          joined_bits = known_bits | first
          joined_bits |= bits if nullable
          joined_sources = nullable ? known_sources | sources : known_sources
          # An item without a possible lookahead belongs to no LR(1) state.
          next if joined_bits == known_bits && joined_sources == known_sources

          reached[target] = [joined_bits, joined_sources]
          queue << target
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

      # The nonterminals after the dots, and the lookaheads that the rest of the items gives them.
      # @rbs (Array[item_core] items) -> Array[expansion]
      def expansions(items)
        joined = {} #: Hash[Integer, expansion]
        items.each do |item|
          symbol_id = next_symbol(item)
          next unless symbol_id && @expanded.key?(symbol_id)

          suffix = rhs_for(item.fetch(0)).drop(item.fetch(1) + 1)
          _symbol_id, first, nullable = joined[symbol_id] || [symbol_id, 0, false]
          joined[symbol_id] = [symbol_id, first | @sets.first_of_sequence(suffix),
                               nullable || @sets.sequence_nullable?(suffix)]
        end
        joined.values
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
