# frozen_string_literal: true

module Ibex
  module ErrorMessages
    # Runs LR actions on stacks that share their lower states, so searches do not repeat the same reductions.
    class ParserStacks
      # One state on top of a shared stack. Stacks with equal states are the same object.
      class Stack
        attr_reader :state #: Integer
        attr_reader :parent #: Stack?
        attr_reader :height #: Integer

        # @rbs @pushed: Hash[Integer, Stack]?
        # @rbs @outcomes: Hash[Array[Integer], Array[outcome]]?

        # @rbs (Integer state, ?Stack? parent) -> void
        def initialize(state, parent = nil)
          @state = state
          @parent = parent
          @height = parent ? parent.height + 1 : 1
        end

        # @rbs (Integer state) -> Stack
        def push(state)
          pushed = (@pushed ||= {}) #: Hash[Integer, Stack]
          pushed[state] ||= Stack.new(state, self)
        end

        # Known outcomes by terminal group. The same group is always the same array.
        # @rbs () -> Hash[Array[Integer], Array[outcome]]
        def outcomes
          empty = {} #: Hash[Array[Integer], Array[outcome]]
          @outcomes ||= empty.compare_by_identity
        end

        # @rbs (Integer count) -> Stack?
        def pop(count)
          stack = self #: Stack?
          count.times { stack = stack&.parent }
          stack
        end

        # @rbs (Integer count) -> Array[Integer]
        def top(count)
          states = [] #: Array[Integer]
          stack = self #: Stack?
          while stack && states.length < count
            states << stack.state
            stack = stack.parent
          end
          states
        end
      end

      # @rbs!
      #   type outcome = [Stack | Integer | nil, Array[Integer]]
      #   type action_groups = Array[[IR::parser_action?, Array[Integer]]]
      #   type open_lists = [Array[outcome], open_lists?]
      #   type work = Array[[Stack, Array[Integer], open_lists]]

      # @rbs @automaton: IR::Automaton
      # @rbs @terminals: Array[Integer]
      # @rbs @eager_reductions: Hash[Integer, IR::reduce_action]
      # @rbs @indices: Array[Integer]
      # @rbs @bottoms: Hash[Integer, Stack]
      # @rbs @action_groups: Hash[Integer, Hash[Array[Integer], action_groups]]

      # @rbs (IR::Automaton automaton, terminals: Array[Integer],
      #   eager_reductions: Hash[Integer, IR::reduce_action]) -> void
      def initialize(automaton, terminals:, eager_reductions:)
        @automaton = automaton
        @terminals = terminals
        @eager_reductions = eager_reductions
        @indices = terminals.each_index.to_a
        @bottoms = {}
        @action_groups = {}
      end

      # @rbs (Integer state) -> Stack
      def bottom(state)
        @bottoms[state] ||= Stack.new(state)
      end

      # What the parser does next, as groups of indices into `terminals`: the stack after a shift, the state that
      # reports an error, or nil for neither.
      # @rbs (Stack initial) -> Array[outcome]
      def outcomes(initial)
        result = [] #: Array[outcome]
        # Pushing more states than exist without reading a token repeats one of them, and then repeats forever.
        height_limit = initial.height + @automaton.states.length
        work = [[initial, @indices, [result, nil]]] #: work
        while (entry = work.pop)
          stack, indices, lists = entry
          groups = action_groups(stack.state, indices)
          groups.each do |action, group|
            reduced = reduce_stack(stack, action)
            if reduced
              follow(work, reduced, group, groups.one? ? lists : [[], lists], height_limit)
            else
              add(lists, [[final_result(stack, action), group]])
            end
          end
        end
        result
      end

      private

      # @rbs (work work, Stack stack, Array[Integer] group, open_lists lists, Integer height_limit) -> void
      def follow(work, stack, group, lists, height_limit)
        known = stack.outcomes[group]
        if known ? open?(lists, known) : stack.height > height_limit
          add(lists, [[nil, group]])
        elsif known
          add(lists, known)
        else
          stack.outcomes[group] = lists.first
          work << [stack, group, lists]
        end
      end

      # @rbs (open_lists? lists, Array[outcome] outcomes) -> void
      def add(lists, outcomes)
        while lists
          lists.first.concat(outcomes)
          lists = lists.last
        end
      end

      # A list that is still open belongs to this chain of reductions, so meeting it again is a cycle.
      # @rbs (open_lists? lists, Array[outcome] outcomes) -> bool
      def open?(lists, outcomes)
        while lists
          return true if lists.first.equal?(outcomes)

          lists = lists.last
        end
        false
      end

      # @rbs (Stack stack, IR::parser_action? action) -> (Stack | Integer | nil)
      def final_result(stack, action)
        case action && action[:type]
        when nil, :error then stack.state
        when :shift
          shift = action #: IR::shift_action
          stack.push(shift[:state])
        end
      end

      # @rbs (Stack stack, IR::parser_action? action) -> Stack?
      def reduce_stack(stack, action)
        return unless action && action[:type] == :reduce

        reduce = action #: IR::reduce_action
        production = @automaton.grammar.productions.fetch(reduce[:production])
        remaining = stack.pop(production.rhs.length)
        target = remaining && @automaton.states.fetch(remaining.state).gotos[production.lhs]
        remaining.push(target) if remaining && target
      end

      # @rbs (Integer state_id, Array[Integer] indices) -> action_groups
      def action_groups(state_id, indices)
        by_indices = {} #: Hash[Array[Integer], action_groups]
        groups = (@action_groups[state_id] ||= by_indices.compare_by_identity)
        groups[indices] ||= group_by_action(state_id, indices)
      end

      # @rbs (Integer state_id, Array[Integer] indices) -> action_groups
      def group_by_action(state_id, indices)
        state = @automaton.states.fetch(state_id)
        groups = indices.group_by do |index|
          @eager_reductions[state_id] || state.actions[@terminals.fetch(index)] || state.default_action
        end.to_a
        groups.one? ? groups.map { |action, _| [action, indices] } : groups
      end
    end
  end
end
