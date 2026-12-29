# frozen_string_literal: true

module Ibex
  module LALR
    # Finds shortest symbol paths on which a conflict really occurs. States merge the lookaheads of several contexts, so
    # the shortest path to a state can be one where the token never follows. Only one token is followed at a time.
    class ConflictPaths
      # An item set of a state, with one bit for each item that the token can follow.
      Node = Struct.new(
        :state, #: Integer
        :followed, #: Integer
        :parent, #: Node?
        :symbol #: Integer?
      )

      # Breadth-first nodes from one entry state for one token.
      Space = Struct.new(
        :token, #: Integer
        :nodes, #: Array[Node]
        :cursor, #: Integer
        :visited #: Hash[Integer, Array[Integer]]
      )

      # @rbs @automaton: IR::Automaton
      # @rbs @grammar: IR::Grammar
      # @rbs @sets: Analysis::Sets
      # @rbs @max_nodes: Integer
      # @rbs @spaces: Hash[[Integer, Integer], Space]
      # @rbs @indexes: Hash[Integer, Hash[item_core, Integer]]
      # @rbs @closures: Hash[[Integer, Integer], Array[[Integer, Array[Integer], bool]]]

      # @rbs (IR::Automaton automaton, max_nodes: Integer) -> void
      def initialize(automaton, max_nodes:)
        @automaton = automaton
        @grammar = automaton.grammar
        @sets = Analysis::Sets.new(@grammar)
        @max_nodes = max_nodes
        @spaces = {}
        @indexes = {}
        @closures = {}
      end

      # @rbs (Integer initial, Integer target, IR::conflict conflict) -> Array[Integer]?
      def find(initial, target, conflict)
        token = @grammar.symbol(conflict[:symbol])&.id
        return unless token

        reductions = reduction_bits(target, conflict)
        needed = conflict[:type] == :reduce_reduce ? 2 : 1
        space = @spaces[[initial, token]] ||= initial_space(initial, token)
        found = each_node(space).find do |node|
          node.state == target && reductions.count { |bit| node.followed[bit] == 1 } >= needed
        end
        path_to(found) if found
      end

      private

      # @rbs (Space space) -> Enumerator[Node, void]
      def each_node(space)
        Enumerator.new do |nodes|
          index = 0
          while index < space.nodes.length || space.cursor < [space.nodes.length, @max_nodes].min
            expand(space) if index == space.nodes.length
            node = space.nodes[index] or next
            nodes << node
            index += 1
          end
        end
      end

      # @rbs (Integer state_id, IR::conflict conflict) -> Array[Integer]
      def reduction_bits(state_id, conflict)
        if conflict[:type] == :shift_reduce
          shift_reduce = conflict #: IR::shift_reduce_conflict
          productions = [shift_reduce[:reduce]]
        else
          reduce_reduce = conflict #: IR::reduce_reduce_conflict
          productions = reduce_reduce[:reductions]
        end
        productions.map { |id| item_indexes(state_id).fetch([id, production(id).rhs.length]) }
      end

      # @rbs (Integer initial, Integer token) -> Space
      def initial_space(initial, token)
        space = Space.new(token, [], 0, {})
        starts = item_indexes(initial).select { |(production, dot), _| production.negative? && dot.zero? }
        followed = token.zero? ? starts.values.sum { |index| 1 << index } : 0
        add_node(space, initial, followed, nil, nil)
        space
      end

      # @rbs (Space space) -> void
      def expand(space)
        node = space.nodes.fetch(space.cursor)
        space.cursor += 1
        indexes = item_indexes(node.state)
        @automaton.states.fetch(node.state).transitions.sort.each do |symbol, target|
          followed = 0
          item_indexes(target).each do |(production, dot), index|
            source = indexes[[production, dot - 1]] if dot.positive?
            followed |= node.followed[source] << index if source
          end
          add_node(space, target, followed, node, symbol)
        end
      end

      # A set that an earlier node of the state covers cannot show a new conflict.
      # @rbs (Space space, Integer state_id, Integer kernel, Node? parent, Integer? symbol) -> void
      def add_node(space, state_id, kernel, parent, symbol)
        followed = close(state_id, kernel, space.token)
        visited = space.visited[state_id] ||= []
        return if visited.any? { |other| (other | followed) == other }

        visited << followed
        space.nodes << Node.new(state_id, followed, parent, symbol)
      end

      # @rbs (Integer state_id, Integer followed, Integer token) -> Integer
      def close(state_id, followed, token)
        closure = @closures[[state_id, token]] ||= closure_edges(state_id, token)
        loop do
          before = followed
          closure.each do |index, children, generated|
            next unless generated || followed[index] == 1

            children.each { |child| followed |= 1 << child }
          end
          return followed if followed == before
        end
      end

      # The items before a nonterminal, the items of its productions, and whether the token always follows these.
      # @rbs (Integer state_id, Integer token) -> Array[[Integer, Array[Integer], bool]]
      def closure_edges(state_id, token)
        indexes = item_indexes(state_id)
        starts = Hash.new { |hash, lhs| hash[lhs] = [] } #: Hash[Integer, Array[Integer]]
        indexes.each { |(id, dot), index| starts[production(id).lhs] << index if dot.zero? && id >= 0 }
        indexes.filter_map do |(id, dot), index|
          rhs = right_side(id, state_id)
          children = starts.fetch(rhs[dot], nil) if dot < rhs.length
          next unless children

          rest = rhs.drop(dot + 1)
          generated = @sets.first_of_sequence(rest)[token] == 1
          next unless generated || @sets.sequence_nullable?(rest)

          [index, children, generated] #: [Integer, Array[Integer], bool]
        end
      end

      # @rbs (Integer state_id) -> Hash[item_core, Integer]
      def item_indexes(state_id)
        @indexes[state_id] ||= @automaton.states.fetch(state_id).items.each_with_index.to_h do |item, index|
          [[item.production, item.dot], index]
        end
      end

      # @rbs (Integer id) -> IR::Production
      def production(id) = @grammar.productions.fetch(id)

      # The negative production has the same number for every entry, and derives the symbol of its entry state.
      # @rbs (Integer id, Integer state_id) -> Array[Integer]
      def right_side(id, state_id)
        return production(id).rhs unless id.negative?

        name = @automaton.entry_states.key(state_id)
        [name && @grammar.symbol(name)&.id].compact
      end

      # @rbs (Node node) -> Array[Integer]
      def path_to(node)
        path = [] #: Array[Integer]
        while (symbol = node.symbol) && (parent = node.parent)
          path << symbol
          node = parent
        end
        path.reverse
      end
    end
  end
end
