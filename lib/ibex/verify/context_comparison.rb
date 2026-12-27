# frozen_string_literal: true
# rbs_inline: enabled

require_relative "../lalr/conflict"

module Ibex
  module Verify
    # Compares parser actions in every context of canonical LR(1) parsing, for inputs of any length.
    #
    # LR(1) closure and GOTO treat each lookahead terminal independently. One terminal therefore needs only
    # the kernel items that it can follow, not whole lookahead sets, and all canonical states are covered
    # without enumerating them. A canonical LR(1) table already has a state for each of them, so it is compared
    # for all terminals at once. Each automaton must have passed the default verification.
    #
    # Where canonical LR(1) has no action, an automaton may reduce, because no later state shifts the terminal
    # either. In all other contexts the actions must agree.
    class ContextComparison
      # @rbs!
      #   type action = [Symbol, Integer?]
      #   type context = [Position, Array[Integer]]
      #   type origins = Hash[Position, Hash[Array[Integer], [context, Integer]?]]

      ERROR = [:error, nil].freeze #: action
      private_constant :ERROR

      # The first context found with different actions. `symbols` lead to it from the entry.
      class Difference
        attr_reader :entry #: String
        attr_reader :symbols #: Array[String]
        attr_reader :terminal #: String
        attr_reader :states #: Array[Integer]
        attr_reader :actions #: Array[ContextComparison::action]

        # @rbs (entry: String, symbols: Array[String], terminal: String, states: Array[Integer],
        #   actions: Array[ContextComparison::action]) -> void
        def initialize(entry:, symbols:, terminal:, states:, actions:)
          @entry = entry
          @symbols = symbols.freeze
          @terminal = terminal
          @states = states.freeze
          @actions = actions.freeze
          freeze
        end
      end

      # The states of the automata after the same symbols, for all lookaheads.
      class Position
        attr_reader :core #: ReferenceCollection::Core
        attr_reader :states #: Array[IR::AutomatonState]

        # The kernel sources and the position after each symbol. No position means that an automaton has no target.
        attr_accessor :edges #: Array[[Integer, Array[Integer], Position?]]?

        # @rbs (ReferenceCollection::Core core, Array[IR::AutomatonState] states) -> void
        def initialize(core, states)
          @core = core
          @states = states
          @edges = nil
        end
      end

      # @rbs @grammar: IR::Grammar
      # @rbs @automata: Array[IR::Automaton]
      # @rbs @max_contexts: Integer
      # @rbs @collection: ReferenceCollection
      # @rbs @positions: Hash[Array[Integer], Position]
      # @rbs @resolver: LALR::ConflictResolver
      # @rbs @resolved: Hash[[Integer, Array[action]], action]

      # One automaton is compared with canonical LR(1), and several automata with each other. They must number
      # symbols and productions as `grammar` does. `max_contexts` bounds the contexts of one walk.
      # @rbs (IR::Grammar grammar, Array[IR::Automaton] automata, ?max_contexts: Integer?,
      #   ?sets: Analysis::Sets) -> void
      def initialize(grammar, automata, max_contexts: nil, sets: Analysis::Sets.new(grammar))
        @grammar = grammar
        @automata = automata
        @max_contexts = max_contexts || [100_000, *automata.map { |automaton| automaton.states.length * 2 }].max
        @collection = ReferenceCollection.new(grammar, merged: true, sets: sets)
        @positions = {}
        @resolver = LALR::ConflictResolver.new(grammar)
        @resolved = {}
      end

      # @rbs () -> Difference?
      def difference
        walks.each do |terminal_ids|
          found = compare(terminal_ids).first
          return found if found
        end
        nil
      end

      # The first difference for each terminal.
      # @rbs () -> Array[Difference]
      def differences = walks.flat_map { |terminal_ids| compare(terminal_ids) }

      private

      # The terminals to follow together.
      # @rbs () -> Array[Array[Integer]]
      def walks
        ids = @grammar.terminals.map(&:id)
        ids &= differing_terminals(ids) unless @automata.one?
        return [] if ids.empty?

        @automata.any? { |automaton| automaton.algorithm == "lr1" } ? [ids] : ids.map { |id| [id] }
      end

      # Automata that act the same on a terminal in all positions also do so in each context, so it needs no walk.
      # @rbs (Array[Integer] terminal_ids) -> Array[Integer]
      def differing_terminals(terminal_ids)
        found = Set.new #: Set[Integer]
        seen = Set.new.compare_by_identity #: Set[Position]
        queue = entry_contexts(0).map(&:first)
        queue.each do |position|
          next unless seen.add?(position)

          targets = edges(position).map(&:last)
          return terminal_ids unless targets.all?

          found.merge(differing_cells(position.states, terminal_ids))
          queue.concat(targets.compact)
        end
        found.to_a
      end

      # @rbs (Array[IR::AutomatonState] states, Array[Integer] terminal_ids) -> Array[Integer]
      def differing_cells(states, terminal_ids)
        same_default = states.map { |state| normalize(state.default_action) }.uniq.one?
        ids = same_default ? states.flat_map { |state| state.actions.keys }.uniq : terminal_ids
        ids.reject { |id| states.map { |state| action(state, id) }.uniq.one? }
      end

      # @rbs (Array[Integer] terminal_ids) -> Array[Difference]
      def compare(terminal_ids)
        scope = terminal_ids.sum { |id| 1 << id }
        origins = {} #: origins
        origins.compare_by_identity
        found = {} #: Hash[Integer, Difference]
        queue = [] #: Array[context]
        entry_contexts(scope).each { |context| visit(context, nil, origins, queue) }
        queue.each do |context|
          position, kernel = context
          lookaheads = position.core.lookaheads(kernel, scope)
          differing_symbols(position, lookaheads, terminal_ids - found.keys).each do |id, actions|
            found[id] ||= report(origins, context, id, actions)
          end
          break if found.length >= terminal_ids.length

          edges(position).each do |symbol_id, indexes, target|
            next unless target

            visit([target, indexes.map { |index| lookaheads.fetch(index) }], [context, symbol_id], origins, queue)
          end
        end
        found.values
      end

      # The terminals with different actions, and the symbols that only some of the tables can shift.
      # @rbs (Position position, Array[Integer] lookaheads,
      #   Array[Integer] terminal_ids) -> Array[[Integer, Array[action]]]
      def differing_symbols(position, lookaheads, terminal_ids)
        found = [] #: Array[[Integer, Array[action]]]
        terminal_ids.each do |id|
          actions = differing_actions(position, lookaheads, id)
          found << [id, actions] if actions
        end
        edges(position).each { |id, _indexes, target| found << [id, []] unless target }
        found
      end

      # @rbs (Position position, Array[Integer] lookaheads, Integer terminal_id) -> Array[action]?
      def differing_actions(position, lookaheads, terminal_id)
        actions = position.states.map { |state| action(state, terminal_id) }
        return if actions.length > 1 && actions.uniq.one?

        candidates = candidates(position.core, lookaheads, terminal_id)
        actions << resolve(terminal_id, candidates) if @automata.one?
        actions unless agree?(candidates, actions)
      end

      # @rbs (context context, [context, Integer]? origin, origins origins, Array[context] queue) -> void
      def visit(context, origin, origins, queue)
        position, kernel = context
        known = (origins[position] ||= {})
        return if known.key?(kernel)
        raise budget_exceeded if queue.length >= @max_contexts

        known[kernel] = origin
        queue << context
      end

      # @rbs (Array[action] candidates, Array[action] actions) -> bool
      def agree?(candidates, actions)
        return actions.none? { |type, _production| %i[shift accept].include?(type) } if candidates.empty?

        actions.uniq.one?
      end

      # @rbs (Integer scope) -> Array[context]
      def entry_contexts(scope)
        kernel = [(1 << (@grammar.symbol("$eof")&.id || 0)) & scope]
        @grammar.starts.each_index.filter_map do |core_id|
          states = @automata.filter_map { |automaton| automaton.entry_states[automaton.grammar.starts[core_id].to_s] }
          [position(core_id, states), kernel] if states.length == @automata.length
        end
      end

      # @rbs (Integer core_id, Array[Integer] state_ids) -> Position
      def position(core_id, state_ids)
        @positions[[core_id, *state_ids]] ||= Position.new(
          @collection.core(core_id), @automata.zip(state_ids).map { |automaton, id| automaton.states.fetch(id || 0) }
        )
      end

      # A terminal that no automaton shifts leads to no context.
      # @rbs (Position position) -> Array[[Integer, Array[Integer], Position?]]
      def edges(position)
        position.edges ||= position.core.shifts.filter_map do |symbol_id, core_id, indexes|
          targets = position.states.zip(@automata).map { |state, automaton| target(state, automaton, symbol_id) }
          next if targets.none? && @grammar.symbol_by_id(symbol_id)&.terminal?

          [symbol_id, indexes, targets.all? ? position(core_id, targets.compact) : nil]
        end
      end

      # @rbs (IR::AutomatonState state, IR::Automaton? automaton, Integer symbol_id) -> Integer?
      def target(state, automaton, symbol_id)
        action = state.actions[symbol_id]
        if action && action[:type] == :shift
          shift = action #: IR::shift_action
          target = shift[:state]
        end
        target ||= state.gotos[symbol_id]
        target if target && automaton&.states&.at(target)
      end

      # @rbs (ReferenceCollection::Core core, Array[Integer] lookaheads, Integer terminal_id) -> Array[action]
      def candidates(core, lookaheads, terminal_id)
        found = [] #: Array[action]
        found << [:shift, nil] if core.shifts.any? { |symbol_id, _target, _items| symbol_id == terminal_id }
        core.completed.each do |index|
          next unless lookaheads.fetch(index)[terminal_id] == 1

          production = core.items.fetch(index).fetch(0)
          found << (production.negative? ? [:accept, nil] : [:reduce, production])
        end
        found
      end

      # The action that conflict resolution chooses in a canonical state.
      # @rbs (Integer terminal_id, Array[action] candidates) -> action
      def resolve(terminal_id, candidates)
        return candidates.fetch(0, ERROR) if candidates.length < 2

        @resolved[[terminal_id, candidates]] ||= begin
          actions = candidates.map do |type, production|
            { type: type, state: 0, production: production }.compact #: IR::parser_action
          end
          normalize(@resolver.resolve(terminal_id, actions).fetch(0))
        end
      end

      # @rbs (IR::AutomatonState state, Integer terminal_id) -> action
      def action(state, terminal_id) = normalize(state.actions.fetch(terminal_id, state.default_action))

      # Shift targets are compared as the states of the next context.
      # @rbs (IR::parser_action? action) -> action
      def normalize(action)
        return ERROR unless action

        return [action[:type], nil] unless action[:type] == :reduce

        reduce = action #: IR::reduce_action
        [:reduce, reduce[:production]]
      end

      # @rbs (origins origins, context context, Integer symbol_id, Array[action] actions) -> Difference
      def report(origins, context, symbol_id, actions)
        symbols = [] #: Array[String]
        cursor = context
        while (origin = origins.fetch(cursor.fetch(0))[cursor.fetch(1)])
          cursor, shifted = origin
          symbols.unshift(symbol_name(shifted))
        end
        Difference.new(
          entry: entry_name(cursor.fetch(0)), symbols: symbols, terminal: symbol_name(symbol_id),
          states: context.fetch(0).states.map(&:id), actions: actions
        )
      end

      # @rbs (Position position) -> String
      def entry_name(position)
        production = position.core.items.map(&:first).select(&:negative?).fetch(0)
        @grammar.starts.fetch(-production - 1)
      end

      # @rbs (Integer id) -> String
      def symbol_name(id) = @grammar.symbol_by_id(id)&.name || id.to_s

      # @rbs () -> BudgetExceeded
      def budget_exceeded
        BudgetExceeded.new(
          "(verify):1:1: context comparison exceeds #{@max_contexts} contexts", bounds: { max_states: @max_contexts }
        )
      end
    end
  end
end
