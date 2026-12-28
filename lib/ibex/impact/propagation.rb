# frozen_string_literal: true
# rbs_inline: enabled

require_relative "graph"

module Ibex
  module Impact
    # One shortest witness for a symbol reached by dependency propagation.
    class Node
      attr_reader :symbol #: Integer
      attr_reader :distance #: Integer
      attr_reader :witness #: Array[Edge]
      attr_reader :kind #: Symbol
      attr_reader :component #: Array[Integer]

      # @rbs (symbol: Integer, distance: Integer, witness: Array[Edge], kind: Symbol, component: Array[Integer]) -> void
      def initialize(symbol:, distance:, witness:, kind:, component:)
        @symbol = symbol
        @distance = distance
        @witness = witness.freeze
        @kind = kind
        @component = component.freeze
        freeze
      end
    end

    # Performs deterministic forward propagation over a dependency graph.
    class Propagation
      # A symbol, its distance from the seeds, and the edges that lead to it.
      # @rbs!
      #   type start = [Integer, Integer, Array[Edge]]

      # @rbs @graph: Graph
      # @rbs (Graph graph) -> void
      def initialize(graph)
        @graph = graph
      end

      # @rbs (Array[Integer] seeds, Symbol kind, ?max_depth: Integer?) -> Hash[Integer, Node]
      def propagate(seeds, kind = :all, max_depth: nil)
        validate_depth(max_depth)
        selected = normalize_seeds(seeds)
        starts = selected.map { |seed| [seed, 0, []] } #: Array[start]
        return spread(starts, kind, kind, max_depth) unless kind.to_sym == :follow

        spread(starts + follow_starts(selected, max_depth), :follow_lhs, kind, max_depth)
      end

      alias call propagate

      private

      # @rbs (Integer?) -> void
      def validate_depth(max_depth)
        return if max_depth.nil? || (max_depth.is_a?(Integer) && max_depth >= 0)

        raise ArgumentError, "impact depth must be a non-negative integer"
      end

      # @rbs (Array[Integer]) -> Array[Integer]
      def normalize_seeds(seeds)
        seeds.uniq.sort.each do |id|
          unless @graph.grammar.symbol_by_id(id)
            raise ArgumentError,
                  "impact seed #{id.inspect} is not a grammar symbol"
          end
        end
      end

      # @rbs (Array[Array[Integer]], Integer) -> Array[Integer]
      def component_index(components, size)
        result = Array.new(size, 0) #: Array[Integer]
        components.each_with_index { |members, id| members.each { |member| result[member] = id } }
        result
      end

      # @rbs (Array[Array[Integer]], Array[Integer], Integer) -> Array[Array[Integer]]
      def component_adjacency(adjacency, component_for, component_count)
        result = Array.new(component_count) { [] } #: Array[Array[Integer]]
        adjacency.each_with_index do |successors, source|
          source_component = component_for.fetch(source)
          successors.each do |target|
            target_component = component_for.fetch(target)
            next if source_component == target_component

            result[source_component] << target_component
          end
        end
        result.each do |successors|
          successors.uniq!
          successors.sort!
        end
        result
      end

      # A change in the FIRST set of a symbol changes the FOLLOW sets of the symbols before it.
      # @rbs (Array[Integer] seeds, Integer? max_depth) -> Array[start]
      def follow_starts(seeds, max_depth)
        nodes = propagate(seeds, :first, max_depth: max_depth)
        @graph.edges(:follow_first).filter_map do |edge|
          node = nodes[edge.source]
          [edge.target, node.distance + 1, node.witness + [edge]] if node
        end
      end

      # @rbs (Array[start] starts, Symbol edge_kind, Symbol kind, Integer? max_depth) -> Hash[Integer, Node]
      def spread(starts, edge_kind, kind, max_depth)
        adjacency = @graph.adjacency(edge_kind)
        components = Analysis::Digraph.send(:strongly_connected_components, adjacency)
        component_for = component_index(components, adjacency.length)
        component_edges = component_adjacency(adjacency, component_for, components.length)
        component_nodes = traverse_components(starts, component_for, component_edges, max_depth)
        build_nodes(component_nodes, components, kind, symbol_witnesses(starts, adjacency, edge_kind))
      end

      # @rbs (Array[start] starts, Array[Integer], Array[Array[Integer]], Integer?) -> Hash[Integer, Integer]
      def traverse_components(starts, component_for, component_edges, max_depth)
        entries = starts.filter_map do |symbol, distance, _witness|
          [component_for.fetch(symbol), distance, nil] unless max_depth && distance > max_depth
        end
        nearest(entries) do |component, distance, _payload|
          next [] if max_depth && distance >= max_depth

          component_edges.fetch(component).map { |target| [target, distance + 1, nil] }
        end.transform_values(&:first)
      end

      # @rbs (Array[start] starts, Array[Array[Integer]], Symbol) -> Hash[Integer, Array[Edge]]
      def symbol_witnesses(starts, adjacency, kind)
        edges = @graph.edges(kind).group_by { |edge| [edge.source, edge.target] }
        entries = starts.map { |symbol, _distance, witness| [symbol, witness.length, witness] }
        nearest(entries) do |symbol, length, witness|
          adjacency.fetch(symbol).map do |target|
            [target, length + 1, witness + [edges.fetch([symbol, target]).fetch(0)]]
          end
        end.transform_values(&:last)
      end

      # Breadth-first search from entries that already have different distances.
      # @rbs (Array[untyped] starts) { (Integer key, Integer distance, untyped payload) -> Array[untyped] } ->
      #   Hash[Integer, [Integer, untyped]]
      def nearest(starts)
        waiting = starts.sort_by.with_index { |(_key, distance), index| [distance, index] }
        queue = [] #: Array[untyped]
        result = {} #: Hash[Integer, [Integer, untyped]]
        until waiting.empty? && queue.empty?
          from_queue = waiting.empty? || (queue.any? && queue.first.fetch(1) < waiting.first.fetch(1))
          key, distance, payload = from_queue ? queue.shift : waiting.shift
          next if result.key?(key)

          result[key] = [distance, payload]
          queue.concat(yield(key, distance, payload))
        end
        result
      end

      # @rbs (Hash[Integer, Integer], Array[Array[Integer]], Symbol, Hash[Integer, Array[Edge]]) -> Hash[Integer, Node]
      def build_nodes(component_nodes, components, kind, witnesses)
        result = {} #: Hash[Integer, Node]
        component_nodes.each do |component, distance|
          members = components.fetch(component).sort
          members.each do |symbol|
            result[symbol] = Node.new(
              symbol: symbol, distance: distance, witness: witnesses.fetch(symbol), kind: kind, component: members
            )
          end
        end
        result.sort.to_h
      end
    end
  end
end
