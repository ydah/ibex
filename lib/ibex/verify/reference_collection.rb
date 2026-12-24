# frozen_string_literal: true
# rbs_inline: enabled

module Ibex
  module Verify
    # Independently derives LR(1) item collections. States are derived when they are first asked for.
    # A merged collection has one state for each kernel and joins the lookaheads of all paths to it,
    # which gives the LALR(1) collection without the canonical states.
    class ReferenceCollection
      # @rbs!
      #   type item = [Integer, Integer]

      # The items of one derived state in sorted order, and the lookahead bits of each item.
      class State
        attr_reader :items #: Array[item]
        attr_reader :lookaheads #: Array[Integer]

        # @rbs (Hash[item, Integer] items) -> void
        def initialize(items)
          sorted = items.sort_by(&:first)
          @items = sorted.map(&:first).freeze
          @lookaheads = sorted.map(&:last).freeze
          freeze
        end
      end

      # @rbs @grammar: IR::Grammar
      # @rbs @merged: bool
      # @rbs @max_states: Integer
      # @rbs @max_items: Integer
      # @rbs @sets: Analysis::Sets
      # @rbs @productions: Hash[Integer, Array[IR::Production]]
      # @rbs @expansions: Hash[item, [Array[item], Integer, bool]]
      # @rbs @indexes: Hash[untyped, Integer]
      # @rbs @kernels: Array[Hash[item, Integer]]
      # @rbs @states: Array[State?]
      # @rbs @transitions: Array[Hash[Integer, Integer]]
      # @rbs @pending: Hash[Integer, bool]
      # @rbs @item_count: Integer

      # The first states are the entries in the order of `starts`.
      # @rbs (IR::Grammar grammar, ?starts: Array[String], ?merged: bool, ?max_states: Integer,
      #   ?max_items: Integer) -> void
      def initialize(grammar, starts: grammar.starts, merged: false, max_states: 100_000, max_items: 1_000_000)
        raise ArgumentError, "max_states must be positive" unless max_states.positive?
        raise ArgumentError, "max_items must be positive" unless max_items.positive?

        @grammar = grammar
        @merged = merged
        @max_states = max_states
        @max_items = max_items
        @sets = Analysis::Sets.new(grammar)
        @productions = grammar.productions.group_by(&:lhs)
        @expansions = {}
        @indexes = {}
        @kernels = []
        @states = []
        @transitions = []
        @pending = {}
        @item_count = 0
        starts.each { |name| state_id({ [-1 - (grammar.starts.index(name) || 0), 0] => 1 << eof_id }) }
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
        state(id)
        @transitions.fetch(id)
      end

      private

      # @rbs (Integer id) -> State
      def derive(id)
        @pending.delete(id)
        items = closure(@kernels.fetch(id))
        account_items(items.length) unless @states[id]
        @transitions[id] = shifted_kernels(items).sort.to_h { |symbol_id, kernel| [symbol_id, state_id(kernel)] }
        @states[id] = State.new(items)
      end

      # @rbs (Hash[item, Integer] kernel) -> Integer
      def state_id(kernel)
        key = @merged ? kernel.keys.sort : kernel.sort
        id = @indexes[key]
        if id
          join(id, kernel) if @merged
          return id
        end
        exceeded(@max_states, "states") if @kernels.length >= @max_states

        @kernels << kernel
        @pending[@kernels.length - 1] = true
        @indexes[key] = @kernels.length - 1
      end

      # New lookaheads in a merged kernel make its state pending again.
      # @rbs (Integer id, Hash[item, Integer] kernel) -> void
      def join(id, kernel)
        known = @kernels.fetch(id)
        return if kernel.all? { |item, bits| known.fetch(item).allbits?(bits) }

        @kernels[id] = known.merge(kernel) { |_item, left, right| left | right }
        @pending[id] = true
      end

      # @rbs (Hash[item, Integer] kernel) -> Hash[item, Integer]
      def closure(kernel)
        items = kernel.dup
        queue = items.keys
        until queue.empty?
          item = queue.shift #: item
          expanded, first, nullable = expansion(item)
          bits = nullable ? first | items.fetch(item) : first
          # Without a lookahead there is no LR(1) item.
          next if bits.zero?

          expanded.each do |target|
            known = items.fetch(target, 0)
            next if known.allbits?(bits)

            items[target] = known | bits
            queue << target
          end
        end
        items
      end

      # The items for the symbol after the dot, and FIRST and nullability of what follows that symbol.
      # @rbs (item item) -> [Array[item], Integer, bool]
      def expansion(item)
        @expansions[item] ||= begin
          _symbol_id, *suffix = rhs_for(item.fetch(0)).drop(item.fetch(1))
          expanded = @productions.fetch(next_symbol(item) || -1, []).map do |production|
            [production.id, 0].freeze #: item
          end
          [expanded, @sets.first_of_sequence(suffix), @sets.sequence_nullable?(suffix)]
        end
      end

      # @rbs (Hash[item, Integer] items) -> Hash[Integer, Hash[item, Integer]]
      def shifted_kernels(items)
        kernels = {} #: Hash[Integer, Hash[item, Integer]]
        items.each do |item, bits|
          symbol_id = next_symbol(item)
          next unless symbol_id

          production_id, dot = item
          (kernels[symbol_id] ||= {})[[production_id, dot + 1]] = bits
        end
        kernels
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

      # @rbs (item item) -> Integer?
      def next_symbol(item)
        production_id, dot = item
        rhs_for(production_id)[dot]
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
