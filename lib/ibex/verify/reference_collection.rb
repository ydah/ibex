# frozen_string_literal: true
# rbs_inline: enabled

module Ibex
  module Verify
    # Independently derives LR(1) item collections. States are derived when they are first asked for.
    # States with the same kernel items share one core, and a state adds only the lookaheads of its kernel.
    # A merged collection has one state for each core and joins the lookaheads of all paths to it, which
    # gives the LALR(1) collection without the canonical states.
    class ReferenceCollection
      # @rbs!
      #   type item = [Integer, Integer]
      #   type shift = [Integer, Integer, Array[Integer]]
      #   type steps = Hash[Integer, [Integer, bool]]

      # The items of states with the same kernel in sorted order. An item has the lookaheads in `generated`
      # in every state, and those of the kernel items in the bit set `inherited`.
      class Core
        attr_reader :items #: Array[item]
        attr_reader :generated #: Array[Integer]
        attr_reader :inherited #: Array[Integer]
        attr_reader :shifts #: Array[shift]
        attr_reader :completed #: Array[Integer]

        # @rbs @sources: Array[Array[Integer]]

        # @rbs (items: Array[item], generated: Array[Integer], inherited: Array[Integer], shifts: Array[shift],
        #   kernel_length: Integer) -> void
        def initialize(items:, generated:, inherited:, shifts:, kernel_length:)
          @items = items
          @generated = generated
          @inherited = inherited
          @shifts = shifts
          @completed = (items.each_index.to_a - shifts.flat_map(&:last)).freeze
          @sources = inherited.map { |bits| kernel_length.times.select { |index| bits[index] == 1 } }
          freeze
        end

        # The lookahead bits of each item, limited to the bits in `scope`.
        # @rbs (Array[Integer] kernel, ?Integer scope) -> Array[Integer]
        def lookaheads(kernel, scope = -1)
          @generated.each_with_index.map do |bits, index|
            bits &= scope
            @sources.fetch(index).each { |source| bits |= kernel.fetch(source) }
            bits
          end
        end
      end

      # One derived state.
      class State
        attr_reader :core #: Core

        # @rbs @kernel: Array[Integer]

        # @rbs (Core core, Array[Integer] kernel) -> void
        def initialize(core, kernel)
          @core = core
          @kernel = kernel
          freeze
        end

        # @rbs () -> Array[item]
        def items = @core.items

        # The lookahead bits of each item.
        # @rbs () -> Array[Integer]
        def lookaheads = @core.lookaheads(@kernel)
      end

      # @rbs @grammar: IR::Grammar
      # @rbs @merged: bool
      # @rbs @max_states: Integer
      # @rbs @max_items: Integer
      # @rbs @sets: Analysis::Sets
      # @rbs @productions: Hash[Integer, Array[IR::Production]]
      # @rbs @steps: Hash[Integer, steps]
      # @rbs @core_indexes: Hash[Array[item], Integer]
      # @rbs @core_kernels: Array[Array[item]]
      # @rbs @cores: Array[Core?]
      # @rbs @indexes: Array[Hash[Array[Integer]?, Integer]]
      # @rbs @core_ids: Array[Integer]
      # @rbs @kernels: Array[Array[Integer]]
      # @rbs @states: Array[State?]
      # @rbs @targets: Array[Array[Integer]]
      # @rbs @pending: Hash[Integer, bool]
      # @rbs @item_count: Integer

      # The first states are the entries in the order of `starts`.
      # @rbs (IR::Grammar grammar, ?starts: Array[String], ?merged: bool, ?max_states: Integer,
      #   ?max_items: Integer, ?sets: Analysis::Sets) -> void
      def initialize(grammar, starts: grammar.starts, merged: false, max_states: 100_000, max_items: 1_000_000,
                     sets: Analysis::Sets.new(grammar))
        raise ArgumentError, "max_states must be positive" unless max_states.positive?
        raise ArgumentError, "max_items must be positive" unless max_items.positive?

        @grammar = grammar
        @merged = merged
        @max_states = max_states
        @max_items = max_items
        @sets = sets
        @productions = grammar.productions.group_by(&:lhs)
        @steps = {}
        @core_indexes = {}
        @core_kernels = []
        @cores = []
        @indexes = []
        @core_ids = []
        @kernels = []
        @states = []
        @targets = []
        @pending = {}
        @item_count = 0
        starts.each { |name| state_id(core_id([[-1 - (grammar.starts.index(name) || 0), 0]]), [1 << eof_id]) }
      end

      # @rbs () -> Array[State]
      def states
        while (id = @pending.first&.first)
          derive(id)
        end
        @states.compact
      end

      # @rbs (Integer id) -> State
      def state(id) = @states[id] || derive(id)

      # @rbs (Integer id) -> Hash[Integer, Integer]
      def transitions(id)
        targets = @targets.fetch(id) if state(id)
        state(id).core.shifts.each_with_index.to_h { |shift, index| [shift.fetch(0), (targets || []).fetch(index)] }
      end

      # @rbs (Integer id) -> Core
      def core(id)
        @cores[id] ||= build_core(@core_kernels.fetch(id))
      end

      private

      # @rbs (Integer id) -> State
      def derive(id)
        @pending.delete(id)
        core = core(@core_ids.fetch(id))
        kernel = @kernels.fetch(id)
        account_items(core.items.length) unless @states[id]
        lookaheads = core.lookaheads(kernel)
        @targets[id] = core.shifts.map do |_symbol_id, target, indexes|
          state_id(target, indexes.map { |index| lookaheads.fetch(index) })
        end
        @states[id] = State.new(core, kernel)
      end

      # @rbs (Integer core_id, Array[Integer] kernel) -> Integer
      def state_id(core_id, kernel)
        known = (@indexes[core_id] ||= {})
        key = @merged ? nil : kernel
        id = known[key]
        if id
          join(id, kernel) if @merged
          return id
        end
        exceeded(@max_states, "states") if @kernels.length >= @max_states

        @core_ids << core_id
        @kernels << kernel.freeze
        @pending[@kernels.length - 1] = true
        known[key] = @kernels.length - 1
      end

      # New lookaheads in a merged kernel make its state pending again.
      # @rbs (Integer id, Array[Integer] kernel) -> void
      def join(id, kernel)
        known = @kernels.fetch(id)
        joined = known.each_with_index.map { |bits, index| bits | kernel.fetch(index) }
        return if joined == known

        @kernels[id] = joined.freeze
        @pending[id] = true
      end

      # @rbs (Array[item] kernel) -> Integer
      def core_id(kernel)
        @core_indexes[kernel] ||= begin
          @core_kernels << kernel.freeze
          @core_kernels.length - 1
        end
      end

      # @rbs (Array[item] kernel) -> Core
      def build_core(kernel)
        entries = kernel.each_with_index.map { |item, index| [item, 0, 1 << index] } #: Array[[item, Integer, Integer]]
        close(kernel).each do |symbol_id, (bits, sources)|
          @productions.fetch(symbol_id).each do |production|
            item = [production.id, 0].freeze #: item
            entries << [item, bits, sources]
          end
        end
        entries.sort_by!(&:first)
        items = entries.map(&:first).freeze
        Core.new(
          items: items, generated: entries.map { |entry| entry.fetch(1) }.freeze, inherited: entries.map(&:last).freeze,
          shifts: shifts(items), kernel_length: kernel.length
        )
      end

      # Finds `generated` and `inherited` for each nonterminal that the kernel expands to. All its items share them.
      # @rbs (Array[item] kernel) -> Hash[Integer, [Integer, Integer]]
      def close(kernel)
        found = {} #: Hash[Integer, [Integer, Integer]]
        pending = kernel.each_with_index.map do |(production_id, dot), index|
          [steps([rhs_for(production_id).drop(dot)]), 0, 1 << index]
        end #: Array[[steps, Integer, Integer]]
        until pending.empty?
          steps, bits, sources = pending.shift #: [steps, Integer, Integer]
          steps.each do |symbol_id, (first, nullable)|
            known = found[symbol_id] || [0, 0] #: [Integer, Integer]
            joined = [known.first | first, known.last] #: [Integer, Integer]
            joined = [joined.first | bits, joined.last | sources] if nullable #: [Integer, Integer]
            # Without a lookahead there is no LR(1) item.
            next if joined == known

            found[symbol_id] = joined
            next_steps = (@steps[symbol_id] ||= steps(@productions.fetch(symbol_id).map(&:rhs)))
            pending << [next_steps, joined.first, joined.last]
          end
        end
        found
      end

      # The nonterminals that start the sequences, with FIRST and nullability of what follows them.
      # @rbs (Array[Array[Integer]] sequences) -> steps
      def steps(sequences)
        found = {} #: steps
        sequences.each do |symbol_id, *suffix|
          next unless symbol_id && @productions.key?(symbol_id)

          first, nullable = found[symbol_id] || [0, false]
          found[symbol_id] = [first | @sets.first_of_sequence(suffix), nullable || @sets.sequence_nullable?(suffix)]
        end
        found
      end

      # @rbs (Array[item] items) -> Array[shift]
      def shifts(items)
        indexes = {} #: Hash[Integer, Array[Integer]]
        items.each_with_index do |(production_id, dot), index|
          symbol_id = rhs_for(production_id)[dot]
          (indexes[symbol_id] ||= []) << index if symbol_id
        end
        indexes.sort.map do |symbol_id, sources|
          kernel = sources.map do |index|
            production_id, dot = items.fetch(index)
            [production_id, dot + 1].freeze #: item
          end
          [symbol_id, core_id(kernel), sources.freeze] #: shift
        end
      end

      # @rbs (Integer count) -> void
      def account_items(count)
        @item_count += count
        exceeded(@max_items, "items") if @item_count > @max_items
      end

      # @rbs (Integer limit, String unit) -> bot
      def exceeded(limit, unit)
        raise BudgetExceeded.new(
          "(verify):1:1: reference collection exceeds #{limit} #{unit}",
          bounds: { max_states: @max_states, max_items: @max_items }
        )
      end

      # @rbs (Integer production_id) -> Array[Integer]
      def rhs_for(production_id)
        return @grammar.productions.fetch(production_id).rhs unless production_id.negative?

        name = @grammar.starts.fetch(-production_id - 1)
        symbol = @grammar.symbol(name) || raise(Ibex::Error, "(verify):1:1: missing start symbol #{name}")
        [symbol.id]
      end

      # @rbs () -> Integer
      def eof_id
        symbol = @grammar.symbol("$eof")
        symbol&.id || raise(Ibex::Error, "(verify):1:1: grammar has no $eof terminal")
      end
    end
  end
end
