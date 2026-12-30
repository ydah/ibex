# frozen_string_literal: true
# rbs_inline: enabled

require "set"

# This class intentionally owns collection and propagation state so the
# single-start compatibility path remains byte-identical.
# rubocop:disable Metrics/AbcSize, Metrics/ClassLength, Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity

module Ibex
  module LALR
    # Builds an LR(0) collection and propagates LALR(1) lookaheads directly
    # over item occurrences. Canonical LR(1) states are never materialized.
    class DirectLookaheads
      AUGMENTED_PRODUCTION = -1 #: Integer
      EMPTY_PRODUCTIONS = Array.new(0).freeze #: Array[IR::Production]
      EMPTY_NODES = Array.new(0).freeze #: Array[Integer]
      private_constant :EMPTY_PRODUCTIONS, :EMPTY_NODES

      attr_reader :lr0_state_count #: Integer?
      attr_reader :lr0_item_count #: Integer?
      attr_reader :propagation_edge_count #: Integer?
      attr_reader :states #: Array[core_set]
      attr_reader :transitions #: transitions

      # @rbs (IR::Grammar grammar, Analysis::Sets sets, ?starts: Array[String]?, ?profile: bool) -> void
      def initialize(grammar, sets, starts: nil, profile: false)
        @grammar = grammar
        @sets = sets
        @grammar_starts = grammar_starts.freeze
        @starts = (starts || @grammar_starts).dup
        raise ArgumentError, "starts must be a nonempty subset of grammar starts" if
          @starts.empty? || (@starts - @grammar_starts).any?

        @productions_by_lhs = grammar.productions.group_by(&:lhs)
        @first_siblings = @productions_by_lhs.values.flat_map do |first, *others|
          others.map { |production| [production.id, first.id] }
        end.to_h
        @augmented_production_ids = @starts.map { |name| AUGMENTED_PRODUCTION - start_index(name) }
        @augmented_rhs = @starts.each_with_index.to_h do |name, index|
          symbol = grammar.symbol(name) || raise(Ibex::Error, "missing start symbol #{name}")
          [@augmented_production_ids.fetch(index), [symbol.id].freeze]
        end.freeze
        @production_rhs = grammar.productions.map(&:rhs).freeze
        @augmented_item_cores = @augmented_rhs.to_h do |production_id, rhs|
          [production_id, item_cores_for(production_id, rhs.length)]
        end.freeze
        @production_item_cores = grammar.productions.map do |production|
          item_cores_for(production.id, production.rhs.length)
        end.freeze
        initialize_item_encoding
        @terminal_ids_by_bits = {} #: Hash[Integer, Array[Integer]]
        @lookaheads_after = {} #: Hash[item_core, [Integer, bool]]
        @lookaheads_after.compare_by_identity
        @lr0_state_count = nil
        @lr0_item_count = nil
        @propagation_edge_count = nil
        @profile = profile
      end

      # Propagate over `collection`, whose first states must be the entries, or over a new LR(0) collection.
      # @rbs (?[Array[core_set], transitions] collection) -> [Array[packed_items], transitions]
      def build(collection = lr0_collection)
        states, transitions = collection
        @states = states
        @transitions = transitions
        lookahead_bits = Hash.new(0) #: Hash[Integer, Integer]
        propagation = propagation_graph(states, transitions, lookahead_bits)
        if @profile
          @lr0_state_count = states.length
          @lr0_item_count = states.sum(&:length)
          @propagation_edge_count = propagation.values.sum(&:length)
        end
        @starts.each_with_index do |_name, index|
          lookahead_bits[node_id(index, augmented_production(index), 0)] |= 1
        end
        propagate(lookahead_bits, propagation)
        [unpack_lookaheads(states, lookahead_bits), transitions]
      end

      # @rbs (Integer index) -> Integer
      def augmented_production(index)
        @augmented_production_ids.fetch(index)
      end

      private

      # @rbs () -> void
      def initialize_item_encoding
        @item_key_stride = [*@augmented_rhs.values, *@production_rhs].map(&:length).max.to_i + 1
        # Negative augmented ids are global to Grammar#starts.  A builder
        # may isolate a non-first entry, so reserve the full global range.
        @production_offset = @grammar_starts.length
        @node_stride = (@production_offset + @production_rhs.length) * @item_key_stride
      end

      # Each symbol is expanded once and a kernel starts after a symbol, so no item occurs twice in a state.
      # A kernel determines its closure, so states are identified before closing them.
      # @rbs () -> [Array[core_set], transitions]
      def lr0_collection
        starts = @starts.each_index.map { |index| [item_core(augmented_production(index), 0)] }
        states = starts.map { |kernel| closure(kernel) }
        transitions = [] #: transitions
        indexes = {} #: Hash[Array[Integer], Integer]
        starts.each_with_index { |kernel, index| indexes[item_key(kernel)] = index }
        cursor = 0
        while cursor < states.length
          transitions[cursor] = {}
          kernels = shifted_kernels(states.fetch(cursor))
          kernels.keys.sort.each do |symbol_id|
            kernel = kernels.fetch(symbol_id)
            target_id = indexes[item_key(kernel)] ||= begin
              states << closure(kernel)
              states.length - 1
            end
            transitions.fetch(cursor)[symbol_id] = target_id
          end
          cursor += 1
        end
        [states, transitions]
      end

      # @rbs (core_set seed) -> core_set
      def closure(seed)
        items = seed.dup
        expanded = {} #: Hash[Integer, bool]
        cursor = 0
        while cursor < items.length
          production_id, dot = items.fetch(cursor)
          cursor += 1
          symbol_id = rhs_for(production_id)[dot]
          next if symbol_id.nil? || expanded[symbol_id]

          first, nullable = lookahead_after(production_id, dot)
          next if first.zero? && !nullable

          expanded[symbol_id] = true
          @productions_by_lhs.fetch(symbol_id, EMPTY_PRODUCTIONS).each do |production|
            items << item_core(production.id, 0)
          end
        end
        items
      end

      # The terminals that can follow the symbol after the dot, and whether the rest of the production can be empty.
      # Without either, the items that this item expands to belong to no LR(1) state.
      # @rbs (Integer production_id, Integer dot) -> [Integer, bool]
      def lookahead_after(production_id, dot)
        @lookaheads_after[item_core(production_id, dot)] ||= begin
          suffix = rhs_for(production_id).drop(dot + 1)
          suffix.empty? ? [0, true] : [@sets.first_of_sequence(suffix), @sets.sequence_nullable?(suffix)]
        end
      end

      # @rbs (core_set items) -> Hash[Integer, core_set]
      def shifted_kernels(items)
        kernels = {} #: Hash[Integer, core_set]
        items.each do |production_id, dot|
          symbol_id = rhs_for(production_id)[dot]
          next unless symbol_id

          (kernels[symbol_id] ||= []) << item_core(production_id, dot + 1)
        end
        kernels
      end

      # Items with equal lookaheads share one frozen set.
      # @rbs (Array[core_set] states, Hash[Integer, Integer] lookahead_bits) -> Array[packed_items]
      def unpack_lookaheads(states, lookahead_bits)
        shared = {} #: Hash[Integer, Set[Integer]]
        states.each_with_index.map do |items, state_id|
          items.to_h do |item|
            bits = lookahead_bits[node_id(state_id, item.fetch(0), item.fetch(1))]
            [item, shared[bits] ||= Set.new(terminal_ids(bits)).freeze]
          end
        end
      end

      # @rbs (Array[core_set] states, transitions transitions, Hash[Integer, Integer] lookahead_bits) ->
      #   Hash[Integer, Array[Integer]]
      def propagation_graph(states, transitions, lookahead_bits)
        edges = Hash.new { |hash, key| hash[key] = [] } #: Hash[Integer, Array[Integer]]
        states.each_with_index do |items, state_id|
          items.each do |production_id, dot|
            add_transition_edge(edges, transitions, state_id, production_id, dot)
            add_closure_relations(edges, lookahead_bits, state_id, production_id, dot)
            next unless dot.zero? && (first = @first_siblings[production_id])

            # The productions of a symbol get the same lookaheads, so the first one passes them on to the others.
            edges[node_id(state_id, first, 0)] << node_id(state_id, production_id, 0)
          end
        end
        edges.each_value(&:uniq!)
        edges
      end

      # @rbs (Hash[Integer, Array[Integer]] edges, transitions transitions,
      #   Integer state_id, Integer production_id, Integer dot) -> void
      def add_transition_edge(edges, transitions, state_id, production_id, dot)
        symbol_id = rhs_for(production_id)[dot]
        return unless symbol_id

        target_state = transitions.fetch(state_id).fetch(symbol_id)
        edges[node_id(state_id, production_id, dot)] << node_id(target_state, production_id, dot + 1)
      end

      # @rbs (Hash[Integer, Array[Integer]] edges, Hash[Integer, Integer] lookahead_bits,
      #   Integer state_id, Integer production_id, Integer dot) -> void
      def add_closure_relations(edges, lookahead_bits, state_id, production_id, dot)
        symbol_id = rhs_for(production_id)[dot]
        productions = @productions_by_lhs[symbol_id] if symbol_id
        return unless productions

        spontaneous, nullable = lookahead_after(production_id, dot)
        return if spontaneous.zero? && !nullable

        target = node_id(state_id, productions.fetch(0).id, 0)
        lookahead_bits[target] |= spontaneous
        edges[node_id(state_id, production_id, dot)] << target if nullable
      end

      # Sources come before their targets except in a cycle, so few passes reach every node.
      # @rbs (Hash[Integer, Integer] lookahead_bits, Hash[Integer, Array[Integer]] edges) -> void
      def propagate(lookahead_bits, edges)
        order = propagation_order(edges)
        changed = true
        while changed
          changed = false
          order.each do |source|
            source_bits = lookahead_bits[source]
            next if source_bits.zero?

            edges.fetch(source).each do |target|
              previous = lookahead_bits[target]
              merged = previous | source_bits
              next if merged == previous

              lookahead_bits[target] = merged
              changed = true
            end
          end
        end
      end

      # The nodes with edges in reverse postorder of a depth-first search.
      # @rbs (Hash[Integer, Array[Integer]] edges) -> Array[Integer]
      def propagation_order(edges)
        order = [] #: Array[Integer]
        visited = {} #: Hash[Integer, bool]
        edges.each_key do |root|
          stack = [root]
          while (node = stack.pop)
            if node.negative?
              order << ~node
            elsif !visited[node] && edges.key?(node)
              visited[node] = true
              stack << ~node
              stack.concat(edges.fetch(node))
            end
          end
        end
        order.reverse!
      end

      # @rbs (Integer state_id, Integer production_id, Integer dot) -> Integer
      def node_id(state_id, production_id, dot)
        ((state_id * @node_stride) + ((production_id + @production_offset) * @item_key_stride) + dot).to_i
      end

      # @rbs (Integer bits) -> Array[Integer]
      def terminal_ids(bits)
        @terminal_ids_by_bits.fetch(bits) do
          selected = [] #: Array[Integer]
          digits = bits.to_s(2).reverse
          id = -1
          selected << id while (id = digits.index("1", id + 1))
          @terminal_ids_by_bits[bits] = selected.freeze
        end
      end

      # @rbs (Integer production_id) -> Array[Integer]
      def rhs_for(production_id)
        return @augmented_rhs.fetch(production_id) if production_id.negative?

        @production_rhs.fetch(production_id)
      end

      # @rbs (Integer production_id, Integer rhs_length) -> Array[item_core]
      def item_cores_for(production_id, rhs_length)
        result = Array.new(rhs_length + 1) #: Array[item_core]
        rhs_length.next.times do |dot|
          core = [production_id, dot].freeze #: item_core
          result[dot] = core
        end
        result.freeze
      end

      # @rbs (Integer production_id, Integer dot) -> item_core
      def item_core(production_id, dot)
        raise IndexError, "invalid item dot: #{dot}" if dot.negative?
        return @augmented_item_cores.fetch(production_id).fetch(dot) if production_id.negative?

        @production_item_cores.fetch(production_id).fetch(dot)
      end

      # @rbs (core_set items) -> Array[Integer]
      def item_key(items)
        items.map do |production_id, dot|
          (((production_id + @production_offset) * @item_key_stride) + dot).to_i
        end.sort!
      end

      # @rbs (String name) -> Integer
      def start_index(name)
        @grammar_starts.index(name) || raise(Ibex::Error, "missing start symbol #{name}")
      end

      # @rbs () -> Array[String]
      def grammar_starts
        return @grammar.starts if @grammar.respond_to?(:starts)

        [@grammar.start]
      end
    end
  end
end

# rubocop:enable Metrics/AbcSize, Metrics/ClassLength, Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
