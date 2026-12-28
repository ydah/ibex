# frozen_string_literal: true
# rbs_inline: enabled

# steep:ignore:start

# The iterative SCC implementation keeps all graph bookkeeping in one pass.
# rubocop:disable Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity, Metrics/BlockLength

module Ibex
  module Analysis
    # Computes the transitive bit-set closure used by the LR lookahead
    # algorithms.  The implementation is iterative so a large grammar cannot
    # exhaust Ruby's call stack merely because its dependency graph is deep.
    module Digraph
      module_function

      # @rbs (Array[Integer] initial, Array[Array[Integer]] edges) -> Array[Integer]
      def closure(initial, edges)
        raise ArgumentError, "digraph edge count does not match values" unless initial.length == edges.length

        values = initial.dup
        # The components come in reverse topological order, so the successors of each one are complete.
        components = strongly_connected_components(edges)
        components.each do |members|
          merged = members.reduce(0) do |bits, vertex|
            edges.fetch(vertex).reduce(bits | values.fetch(vertex)) { |sum, successor| sum | values.fetch(successor) }
          end
          members.each { |vertex| values[vertex] = merged }
        end
        values
      end

      # @rbs (Array[Array[Integer]] edges) -> Array[Array[Integer]]
      def strongly_connected_components(edges)
        index = 0
        indexes = Array.new(edges.length)
        lowlinks = Array.new(edges.length)
        on_stack = Array.new(edges.length, false)
        stack = []
        components = []
        visit = lambda do |root|
          frames = [[root, 0, false]]
          until frames.empty?
            vertex, offset, entered = frames[-1]
            unless entered
              indexes[vertex] = index
              lowlinks[vertex] = index
              index += 1
              stack << vertex
              on_stack[vertex] = true
              frames[-1][2] = true
            end

            successors = edges.fetch(vertex)
            if offset < successors.length
              successor = successors.fetch(offset)
              frames[-1][1] += 1
              if indexes[successor].nil?
                frames << [successor, 0, false]
              elsif on_stack[successor]
                lowlinks[vertex] = [lowlinks[vertex], indexes[successor]].min
              end
              next
            end

            if lowlinks[vertex] == indexes[vertex]
              component = []
              loop do
                member = stack.pop
                on_stack[member] = false
                component << member
                break if member == vertex
              end
              components << component.sort
            end
            frames.pop
            next if frames.empty?

            parent = frames[-1][0]
            lowlinks[parent] = [lowlinks[parent], lowlinks[vertex]].min
          end
        end
        edges.each_index { |vertex| visit.call(vertex) if indexes[vertex].nil? }
        components
      end
      private_class_method :strongly_connected_components
    end
  end
end

# rubocop:enable Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity, Metrics/BlockLength
# steep:ignore:end
