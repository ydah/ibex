# frozen_string_literal: true
# rbs_inline: enabled

require "set"
require_relative "canonical_collection"

module Ibex
  module LALR
    # Builds deterministic SLR, direct LALR(1), or canonical LR(1) automata.
    # rubocop:disable Metrics/ClassLength -- collection strategies share one action/conflict construction path.
    class Builder
      AUGMENTED_PRODUCTION = -1 #: Integer

      ALGORITHMS = %i[slr lalr ielr lr1].freeze #: Array[Symbol]
      LALR_STRATEGIES = %i[direct canonical_merge].freeze #: Array[Symbol]
      IELR_STRATEGIES = %i[direct partition].freeze #: Array[Symbol]

      # @rbs @grammar: IR::Grammar
      # @rbs @algorithm: Symbol
      # @rbs @lalr_strategy: Symbol
      # @rbs @ielr_strategy: Symbol
      # @rbs @sets: Analysis::Sets
      # @rbs @resolver: ConflictResolver
      # @rbs @metrics: BuildMetrics?
      # @rbs @start_names: Array[String]
      # @rbs @entry_isolation: bool
      # @rbs @attribute_entries: bool
      # @rbs @profile: bool
      # @rbs @remove_unreachable: bool

      attr_reader :metrics #: BuildMetrics?

      # @rbs (IR::Grammar grammar, ?algorithm: Symbol | String, ?lalr_strategy: Symbol | String,
      #   ?ielr_strategy: Symbol | String,
      #   ?entry_isolation: bool, ?starts: Array[String]?, ?attribute_entries: bool, ?profile: bool,
      #   ?remove_unreachable: bool) -> void
      def initialize(grammar, algorithm: :lalr, lalr_strategy: :direct, entry_isolation: false,
                     ielr_strategy: :partition, starts: nil, attribute_entries: true, profile: false,
                     remove_unreachable: false)
        unless ALGORITHMS.include?(algorithm.to_sym)
          raise ArgumentError, "unknown parser algorithm #{algorithm.inspect}"
        end
        unless LALR_STRATEGIES.include?(lalr_strategy.to_sym)
          raise ArgumentError, "unknown LALR construction strategy #{lalr_strategy.inspect}"
        end
        unless IELR_STRATEGIES.include?(ielr_strategy.to_sym)
          raise ArgumentError, "unknown IELR construction strategy #{ielr_strategy.inspect}"
        end

        @grammar = grammar
        @algorithm = algorithm.to_sym
        @lalr_strategy = lalr_strategy.to_sym
        @ielr_strategy = ielr_strategy.to_sym
        @sets = Analysis::Sets.new(grammar)
        @resolver = ConflictResolver.new(grammar)
        @metrics = nil
        @start_names = starts || grammar.starts
        if @start_names.empty? || (@start_names - grammar.starts).any?
          raise ArgumentError, "starts must be a nonempty subset of grammar starts"
        end

        @entry_isolation = entry_isolation
        @attribute_entries = attribute_entries
        @profile = profile
        @remove_unreachable = remove_unreachable
      end

      # @rbs () -> IR::Automaton
      def build
        return build_isolated_automaton if @entry_isolation && @start_names.length > 1

        merged_items, merged_transitions, collection = automaton_collection
        states = build_states(merged_items, merged_transitions)
        states = OnErrorReductions.apply(@grammar, states)
        states = DefaultReductions.apply(states, terminal_ids: @grammar.terminals.map(&:id))
        entry_states = entry_states_for(merged_items)
        if @remove_unreachable
          complete = states.length
          states, mapping = UnreachableStates.remove(states, entry_states.values.uniq)
          entry_states = entry_states.transform_values { |state_id| mapping.fetch(state_id) }
          collection[:ielr_unreachable_removed] = complete - states.length if collection.respond_to?(:[]=)
        end
        states = attribute_entry_conflicts(states, entry_states) if @attribute_entries && @start_names.length > 1
        summary = conflict_summary(states)
        final_items, final_lookahead_items = profiled_final_item_counts(states)
        @metrics = build_metrics(collection, states.length, final_items, final_lookahead_items)
        build_output_automaton(states: states, conflict_summary: summary, entry_states: entry_states)
      end

      private

      # @rbs (states: Array[IR::AutomatonState], conflict_summary: IR::conflict_summary,
      #   entry_states: Hash[String, Integer]) -> IR::Automaton
      def build_output_automaton(states:, conflict_summary:, entry_states:)
        IR::Automaton.new(
          grammar: @grammar, states: states, conflict_summary: conflict_summary,
          algorithm: algorithm_name, entry_states: entry_states,
          entry_construction: output_entry_construction || raise(Ibex::Error, "missing entry construction")
        )
      end

      # @rbs (Array[IR::AutomatonState] states) -> IR::conflict_summary
      def conflict_summary(states)
        conflicts = states.flat_map(&:conflicts)
        shift_reduce = conflicts.select { |item| item[:type] == :shift_reduce }
        counted_shift_reduce = shift_reduce.count { |item| item.dig(:resolution, :by) == :default_shift }
        summary = { sr: counted_shift_reduce,
                    resolved_sr: shift_reduce.length - counted_shift_reduce,
                    rr: conflicts.count { |item| item[:type] == :reduce_reduce },
                    expected_sr: @grammar.expect,
                    expectation_met: counted_shift_reduce == @grammar.expect } #: IR::conflict_summary
        expected_rr = @grammar.expect_rr
        if expected_rr
          summary[:expected_rr] = expected_rr
          summary[:rr_expectation_met] = summary[:rr] == expected_rr
        end
        summary
      end

      # @rbs () -> [Array[packed_items], transitions, build_collection]
      def automaton_collection
        return ielr_collection if @algorithm == :ielr
        return canonical_lr1_collection if @algorithm == :lr1
        return merged_canonical_collection(:canonical_merge) if @lalr_strategy == :canonical_merge
        return merged_canonical_collection(:canonical_merge_multi_entry) if @grammar.starts.length > 1

        direct_collection
      end

      # @rbs () -> [Array[packed_items], transitions, build_collection]
      def ielr_collection
        return ielr_direct_collection if @ielr_strategy == :direct

        collection = canonical_collection
        partition = IELRPartition.new(@grammar, collection, profile: @profile)
        items, transitions = merge_canonical(collection, partition.build)
        profile = canonical_profile(collection, strategy: :ielr_partition)
        profile[:ielr_initial_partitions] = partition.initial_partition_count
        profile[:ielr_final_partitions] = partition.final_partition_count
        [items, transitions, profile]
      end

      # @rbs () -> [Array[packed_items], transitions, build_collection]
      def ielr_direct_collection
        require_relative "ielr/pipeline"
        pipeline = IELR::Pipeline.new(@grammar, @sets, starts: @start_names, profile: @profile)
        pipeline.build
      end

      # @rbs () -> [Array[packed_items], transitions, build_collection]
      def canonical_lr1_collection
        collection = canonical_collection
        items, transitions = merge_canonical(collection, collection.core_ids.each_index.map { |state_id| [state_id] })
        [items, transitions, canonical_profile(collection, strategy: :canonical_lr1)]
      end

      # @rbs (Symbol strategy) -> [Array[packed_items], transitions, build_collection]
      def merged_canonical_collection(strategy)
        collection = canonical_collection
        items, transitions = merge_canonical(collection, collection.members_by_core)
        apply_slr_lookaheads(items) if @algorithm == :slr
        [items, transitions, canonical_profile(collection, strategy: strategy)]
      end

      # @rbs () -> untyped
      def direct_collection
        direct = DirectLookaheads.new(@grammar, @sets, profile: @profile)
        items, transitions = direct.build
        apply_slr_lookaheads(items) if @algorithm == :slr
        profile = {
          construction_states: items.length, canonical_states: nil, strategy: :direct_lalr,
          lr0_states: direct.lr0_state_count, lr0_items: direct.lr0_item_count, canonical_items: nil,
          propagation_edges: direct.propagation_edge_count,
          ielr_initial_partitions: nil, ielr_final_partitions: nil,
          ielr_annotations: nil, ielr_annotated_states: nil, ielr_inadequacies: nil,
          ielr_split_stable_discarded: nil, ielr_lalr_states: nil, ielr_split_states: nil,
          ielr_unreachable_removed: nil, ielr_remergeable_candidates: nil
        }
        [items, transitions, profile]
      end

      # @rbs (CanonicalCollection states, strategy: Symbol) -> build_collection
      def canonical_profile(states, strategy:)
        cores = states.cores if @profile
        {
          construction_states: states.length, canonical_states: states.length, strategy: strategy,
          lr0_states: cores&.length, lr0_items: cores&.sum { |core| core.items.length },
          canonical_items: @profile ? states.item_count : nil,
          propagation_edges: nil, ielr_initial_partitions: nil, ielr_final_partitions: nil,
          ielr_annotations: nil, ielr_annotated_states: nil, ielr_inadequacies: nil,
          ielr_split_stable_discarded: nil, ielr_lalr_states: nil, ielr_split_states: nil,
          ielr_unreachable_removed: nil, ielr_remergeable_candidates: nil
        }
      end

      # @rbs (Array[IR::AutomatonState] states) -> [Integer?, Integer?]
      def profiled_final_item_counts(states)
        return [nil, nil] unless @profile

        [states.sum { |state| state.items.length },
         states.sum { |state| state.items.sum { |item| item.lookaheads.length } }]
      end

      # @rbs (build_collection collection, Integer final_states, Integer? final_items,
      #   Integer? final_lookahead_items) -> BuildMetrics
      def build_metrics(collection, final_states, final_items, final_lookahead_items)
        BuildMetrics.new(
          construction_states: collection.fetch(:construction_states),
          canonical_states: collection.fetch(:canonical_states),
          strategy: collection.fetch(:strategy),
          lr0_states: collection.fetch(:lr0_states),
          lr0_items: collection.fetch(:lr0_items),
          canonical_items: collection.fetch(:canonical_items),
          propagation_edges: collection.fetch(:propagation_edges),
          ielr_initial_partitions: collection.fetch(:ielr_initial_partitions),
          ielr_final_partitions: collection.fetch(:ielr_final_partitions),
          ielr_annotations: collection.fetch(:ielr_annotations, nil),
          ielr_annotated_states: collection.fetch(:ielr_annotated_states, nil),
          ielr_inadequacies: collection.fetch(:ielr_inadequacies, nil),
          ielr_split_stable_discarded: collection.fetch(:ielr_split_stable_discarded, nil),
          ielr_lalr_states: collection.fetch(:ielr_lalr_states, nil),
          ielr_split_states: collection.fetch(:ielr_split_states, nil),
          ielr_unreachable_removed: collection.fetch(:ielr_unreachable_removed, nil),
          ielr_remergeable_candidates: collection.fetch(:ielr_remergeable_candidates, nil),
          final_states: final_states, final_items: final_items, final_lookahead_items: final_lookahead_items
        )
      end

      # @rbs () -> String
      def algorithm_name
        { lalr: "lalr1", ielr: "ielr1" }.fetch(@algorithm, @algorithm.to_s)
      end

      # @rbs () -> CanonicalCollection
      def canonical_collection
        CanonicalCollection.new(@grammar, @sets, starts: @start_names.map { |name| augmented_production(name) })
      end

      # Joins each group of canonical states with one core and congruent transitions into a state.
      # @rbs (CanonicalCollection collection, Array[Array[Integer]] groups) -> [Array[packed_items], transitions]
      def merge_canonical(collection, groups)
        indexes = [] #: Array[Integer]
        groups.each_with_index { |members, id| members.each { |state_id| indexes[state_id] = id } }
        shared = {} #: Hash[Integer?, Set[Integer]]
        items = groups.map do |members|
          bits = collection.joined_lookaheads(members)
          collection.core(members.fetch(0)).items.zip(bits).to_h do |item, lookaheads|
            [item, shared[lookaheads] ||= Set.new(terminal_ids(lookaheads.to_i)).freeze]
          end
        end
        transitions = groups.map do |members|
          collection.transitions(members.fetch(0)).transform_values { |target| indexes.fetch(target) }
        end
        [items, transitions]
      end

      # @rbs (Integer bits) -> Array[Integer]
      def terminal_ids(bits)
        digits = bits.to_s(2).reverse
        ids = [] #: Array[Integer]
        id = -1
        ids << id while (id = digits.index("1", id + 1))
        ids
      end

      # @rbs (Array[packed_items] states) -> void
      def apply_slr_lookaheads(states)
        states.each do |items|
          items.each_key do |item|
            production_id, dot = item
            next unless dot == rhs_for(production_id).length

            items[item] = Set.new(slr_lookaheads(production_id))
          end
        end
      end

      # @rbs (Integer production_id) -> Array[Integer]
      def slr_lookaheads(production_id)
        return [0] if production_id.negative?

        lhs = @grammar.productions.fetch(production_id).lhs
        terminal_ids(@sets.follow_bits.fetch(lhs))
      end

      # States share the items that have the same lookahead set.
      # @rbs (Array[packed_items] merged_items, transitions transitions) -> Array[IR::AutomatonState]
      def build_states(merged_items, transitions)
        shared = {} #: Hash[Set[Integer], Hash[item_core, IR::AutomatonItem]]
        shared.compare_by_identity
        merged_items.each_with_index.map do |item_map, state_id|
          items = item_map.sort_by(&:first).map do |core, lookaheads|
            (shared[lookaheads] ||= {})[core] ||= automaton_item(core, lookaheads)
          end
          build_state(state_id, items, transitions[state_id])
        end
      end

      # @rbs (item_core core, Set[Integer] lookaheads) -> IR::AutomatonItem
      def automaton_item(core, lookaheads)
        production, dot = core
        visible_production = production.negative? ? AUGMENTED_PRODUCTION : production
        IR::AutomatonItem.new(production: visible_production, dot: dot, lookaheads: lookaheads.to_a)
      end

      # @rbs (Integer state_id, Array[IR::AutomatonItem] items, Hash[Integer, Integer] transitions) -> IR::AutomatonState
      def build_state(state_id, items, transitions)
        candidates = Hash.new { |hash, key| hash[key] = Array.new(0) } #: Hash[Integer, Array[IR::parser_action]]
        gotos = {} #: Hash[Integer, Integer]
        transitions.each do |symbol_id, target|
          grammar_symbol = @grammar.symbol_by_id(symbol_id)
          raise Ibex::Error, "missing grammar symbol id #{symbol_id}" unless grammar_symbol

          if grammar_symbol.terminal?
            candidates[symbol_id] << { type: :shift, state: target }
          else
            gotos[symbol_id] = target
          end
        end
        add_completed_actions(items, candidates)
        actions, conflicts = resolve_actions(state_id, candidates)
        conflicts = conflicts.map { |conflict| attribute_midrule_conflict(conflict) }
        IR::AutomatonState.new(id: state_id, items: items, transitions: transitions, actions: actions,
                               gotos: gotos, conflicts: conflicts)
      end

      # Conflict hashes are produced locally immediately before this boundary.
      # Both conflict variants carry the same optional midrule provenance field.
      # @rbs (IR::conflict conflict) -> IR::conflict
      def attribute_midrule_conflict(conflict)
        production_ids = if conflict[:type] == :shift_reduce
                           [conflict[:reduce]]
                         else
                           conflict[:reductions]
                         end #: Array[Integer]
        origins = production_ids.filter_map do |production_id|
          production = @grammar.productions.fetch(production_id)
          production.origin[:loc] if production.origin[:kind] == :inline_action
        end
        result = conflict.dup #: Hash[Symbol, untyped]
        result[:midrule_origins] = origins.uniq unless origins.empty?
        result #: IR::conflict
      end

      # @rbs (Array[IR::AutomatonItem] items, Hash[Integer, Array[IR::parser_action]] candidates) -> void
      def add_completed_actions(items, candidates)
        items.each do |item|
          next unless item.dot == rhs_for(item.production).length

          action = if item.production.negative?
                     { type: :accept } #: IR::accept_action
                   else
                     { type: :reduce, production: item.production } #: IR::reduce_action
                   end
          item.lookaheads.each { |lookahead| candidates[lookahead] << action }
        end
      end

      # @rbs (Integer state_id, Hash[Integer, Array[IR::parser_action]] candidates) ->
      #   [Hash[Integer, IR::parser_action], Array[IR::conflict]]
      def resolve_actions(state_id, candidates)
        actions = {} #: Hash[Integer, IR::parser_action]
        conflicts = [] #: Array[IR::conflict]
        candidates.keys.sort.each do |token_id|
          action, found = @resolver.resolve(token_id, candidates[token_id], state_id: state_id)
          raise Ibex::Error, "empty parser action candidates" unless action

          actions[token_id] = action
          conflicts.concat(found)
        end
        [actions, conflicts]
      end

      # @rbs (Integer production_id) -> Array[Integer]
      def rhs_for(production_id)
        if production_id.negative?
          name = start_name_for_augmented(production_id)
          start = @grammar.symbol(name) || raise(Ibex::Error, "missing start symbol #{name}")
          return [start.id]
        end

        @grammar.productions.fetch(production_id).rhs
      end

      # @rbs (String name) -> Integer
      def augmented_production(name)
        index = @grammar.starts.index(name)
        raise Ibex::Error, "missing start symbol #{name}" unless index

        AUGMENTED_PRODUCTION - index
      end

      # @rbs (Integer production_id) -> String
      def start_name_for_augmented(production_id)
        @grammar.starts.fetch(-production_id - 1)
      end

      # @rbs (Array[packed_items] items) -> Hash[String, Integer]
      def entry_states_for(items)
        @start_names.to_h do |name|
          production = augmented_production(name)
          state = items.index { |item_map| item_map.key?([production, 0]) }
          raise Ibex::Error, "missing initial state for start symbol #{name}" unless state

          [name, state]
        end
      end

      # @rbs () -> IR::Automaton
      def build_isolated_automaton
        entries = @start_names.map { |name| isolated_entry(name) }
        states = [] #: Array[IR::AutomatonState]
        entry_states = {} #: Hash[String, Integer]
        construction_states = 0
        canonical_counts = [] #: Array[Integer?]
        entries.each do |name, automaton, metrics|
          offset = states.length
          entry_states[name] = offset + automaton.entry_states.fetch(name)
          states.concat(automaton.states.map { |state| offset_state(state, offset, name) })
          construction_states += metrics.construction_states
          canonical_counts << metrics.canonical_states
        end
        canonical_states = canonical_counts.compact.sum if canonical_counts.none?(&:nil?)
        @metrics = isolated_metrics(entries, construction_states, canonical_states, states.length)
        build_output_automaton(
          states: states, conflict_summary: conflict_summary(states), entry_states: entry_states
        )
      end

      # @rbs (Array[[String, IR::Automaton, BuildMetrics]] entries, Integer construction_states,
      #   Integer? canonical_states, Integer final_states) -> BuildMetrics
      def isolated_metrics(entries, construction_states, canonical_states, final_states)
        BuildMetrics.new(
          construction_states: construction_states, canonical_states: canonical_states,
          final_states: final_states, strategy: :entry_isolation,
          lr0_states: sum_optional_metric(entries, :lr0_states),
          lr0_items: sum_optional_metric(entries, :lr0_items),
          canonical_items: sum_optional_metric(entries, :canonical_items),
          final_items: sum_optional_metric(entries, :final_items),
          final_lookahead_items: sum_optional_metric(entries, :final_lookahead_items),
          propagation_edges: sum_optional_metric(entries, :propagation_edges),
          ielr_initial_partitions: sum_optional_metric(entries, :ielr_initial_partitions),
          ielr_final_partitions: sum_optional_metric(entries, :ielr_final_partitions),
          ielr_annotations: sum_optional_metric(entries, :ielr_annotations),
          ielr_annotated_states: sum_optional_metric(entries, :ielr_annotated_states),
          ielr_inadequacies: sum_optional_metric(entries, :ielr_inadequacies),
          ielr_split_stable_discarded: sum_optional_metric(entries, :ielr_split_stable_discarded),
          ielr_lalr_states: sum_optional_metric(entries, :ielr_lalr_states),
          ielr_split_states: sum_optional_metric(entries, :ielr_split_states),
          ielr_unreachable_removed: sum_optional_metric(entries, :ielr_unreachable_removed),
          ielr_remergeable_candidates: sum_optional_metric(entries, :ielr_remergeable_candidates)
        )
      end

      # @rbs (Array[[String, IR::Automaton, BuildMetrics]] entries, Symbol method) -> Integer?
      def sum_optional_metric(entries, method)
        values = entries.map { |_name, _automaton, metrics| metrics.public_send(method) }
        values.compact.sum if values.none?(&:nil?)
      end

      # @rbs () -> String?
      def output_entry_construction
        @entry_isolation ? "isolated" : "shared"
      end

      # @rbs (String name) -> [String, IR::Automaton, BuildMetrics]
      def isolated_entry(name)
        builder = self.class.new(
          @grammar, algorithm: @algorithm, lalr_strategy: @lalr_strategy,
                    ielr_strategy: @ielr_strategy,
                    starts: [name], entry_isolation: true, attribute_entries: false, profile: @profile,
                    remove_unreachable: @remove_unreachable
        )
        automaton = builder.build
        metrics = builder.metrics
        raise Ibex::Error, "missing build metrics for start symbol #{name}" unless metrics

        [name, automaton, metrics]
      end

      # @rbs (IR::AutomatonState state, Integer offset, String entry) -> IR::AutomatonState
      def offset_state(state, offset, entry)
        actions = state.actions.transform_values { |action| offset_action(action, offset) }
        conflicts = state.conflicts.map { |conflict| offset_conflict(conflict, offset, entry) }
        IR::AutomatonState.new(
          id: state.id + offset, items: state.items,
          transitions: state.transitions.transform_values { |target| target + offset },
          actions: actions, gotos: state.gotos.transform_values { |target| target + offset },
          default_action: offset_default_action(state.default_action, offset), conflicts: conflicts
        )
      end

      # @rbs (IR::parser_action action, Integer offset) -> IR::parser_action
      def offset_action(action, offset)
        return action unless action[:type] == :shift

        shift = action #: IR::shift_action
        { type: :shift, state: shift[:state] + offset }
      end

      # @rbs (IR::parser_action? action, Integer offset) -> IR::parser_action?
      def offset_default_action(action, offset)
        action && offset_action(action, offset)
      end

      # @rbs (IR::conflict conflict, Integer offset, String entry) -> IR::conflict
      def offset_conflict(conflict, offset, entry)
        if conflict[:type] == :shift_reduce
          shift_reduce = conflict #: IR::shift_reduce_conflict
          shifted = shift_reduce.dup #: IR::shift_reduce_conflict
          shifted[:shift_to] = shift_reduce[:shift_to] + offset
          shifted[:entries] = [entry]
          return shifted
        end

        reduce_reduce = conflict #: IR::reduce_reduce_conflict
        shifted = reduce_reduce.dup #: IR::reduce_reduce_conflict
        shifted[:entries] = [entry]
        shifted
      end

      # @rbs (Array[IR::AutomatonState] states, Hash[String, Integer] entry_states) ->
      #   Array[IR::AutomatonState]
      def attribute_entry_conflicts(states, entry_states)
        reachability = entry_reachability(states, entry_states)
        isolated = isolated_conflict_fingerprints
        states.map do |state|
          conflicts = state.conflicts.map do |conflict| # @type var conflict: IR::conflict
            entries = @start_names.select { |name| reachability.fetch(state.id).include?(name) }
            attributed = conflict.dup #: IR::conflict
            attributed[:entries] = entries
            attributed[:composite] = true unless isolated.include?(conflict_fingerprint(conflict))
            attributed
          end #: Array[IR::conflict]
          IR::AutomatonState.new(
            id: state.id, items: state.items, transitions: state.transitions, actions: state.actions,
            gotos: state.gotos, default_action: state.default_action, conflicts: conflicts
          )
        end
      end

      # @rbs (Array[IR::AutomatonState] states, Hash[String, Integer] entry_states) -> Array[Array[String]]
      def entry_reachability(states, entry_states)
        reachable = Array.new(states.length) { [] } #: Array[Array[String]]
        entry_states.each do |name, initial|
          queue = [initial]
          visited = {} #: Hash[Integer, bool]
          until queue.empty?
            state_id = queue.shift
            next if visited[state_id]

            visited[state_id] = true
            reachable.fetch(state_id) << name
            states.fetch(state_id).transitions.each_value { |target| queue << target }
          end
        end
        reachable
      end

      # @rbs () -> Set[conflict_fingerprint]
      def isolated_conflict_fingerprints
        @start_names.each_with_object(Set.new) do |name, fingerprints|
          isolated = self.class.new(
            @grammar, algorithm: @algorithm, lalr_strategy: @lalr_strategy,
                      ielr_strategy: @ielr_strategy,
                      starts: [name], attribute_entries: false
          ).build
          isolated.states.each do |state|
            state.conflicts.each { |conflict| fingerprints << conflict_fingerprint(conflict) }
          end
        end
      end

      # @rbs (IR::conflict conflict) -> conflict_fingerprint
      def conflict_fingerprint(conflict)
        reductions = if conflict[:type] == :shift_reduce
                       [conflict[:reduce]]
                     else
                       conflict[:reductions]
                     end #: Array[Integer]
        [conflict[:type], conflict[:symbol], reductions]
      end
    end
    # rubocop:enable Metrics/ClassLength
  end
end
