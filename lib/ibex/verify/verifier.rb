# frozen_string_literal: true
# rbs_inline: enabled

module Ibex
  module Verify
    # Checks Automaton IR semantics against an independently derived collection.
    # rubocop:disable Metrics/ClassLength -- V1-V9 share one violation and item-identity model.
    class Verifier
      # @rbs!
      #   type derived_state = [Array[ReferenceCollection::item], Array[Integer]]

      # @rbs @item_lookaheads: Hash[IR::AutomatonState, Hash[ReferenceCollection::item, Integer]]
      # @rbs @item_bits: Hash[IR::AutomatonItem, [ReferenceCollection::item, Integer]]

      DEFAULT_CHECKS = %w[V1 V3 V4 V6 V7 V8].freeze #: Array[String]
      STRICT_CHECKS = %w[V2 V5 V9].freeze #: Array[String]
      DEFAULT_MAX_STATES = 100_000 #: Integer
      DEFAULT_MAX_ITEMS = 1_000_000 #: Integer
      ERROR_ACTION = { type: :error }.freeze #: IR::error_action

      # A complete automaton has as many states and items as its reference, so the default limits admit those.
      # @rbs (IR::Automaton automaton, ?strict: bool, ?max_states: Integer?, ?max_items: Integer?) -> void
      def initialize(automaton, strict: false, max_states: nil, max_items: nil)
        @automaton = automaton
        @grammar = automaton.grammar
        @strict = strict
        @max_states = max_states || [DEFAULT_MAX_STATES, automaton.states.length].max
        @max_items = max_items || [DEFAULT_MAX_ITEMS, automaton.states.sum { |state| state.items.length }].max
        @violations = [] #: Array[Violation]
        @sets = Analysis::Sets.new(@grammar)
        item_lookaheads = {} #: Hash[IR::AutomatonState, Hash[ReferenceCollection::item, Integer]]
        @item_lookaheads = item_lookaheads.compare_by_identity
        item_bits = {} #: Hash[IR::AutomatonItem, [ReferenceCollection::item, Integer]]
        @item_bits = item_bits.compare_by_identity
      end

      # @rbs () -> Result
      def verify
        @violations.clear
        verify_grammar_digest
        verify_item_collection
        verify_transitions_and_actions
        verify_table_formats
        verify_reachability_and_productivity
        verify_epsilon_termination
        verify_conflict_determinism
        verify_ielr_adequacy if @strict
        Result.new(
          algorithm: @automaton.algorithm, strict: @strict,
          checks: DEFAULT_CHECKS + (@strict ? STRICT_CHECKS : []),
          violations: @violations,
          bounds: { max_states: @max_states, max_items: @max_items }
        )
      end

      private

      # V9 compares the resolved actions of an IELR table with canonical LR(1) in every context.
      # @rbs () -> void
      def verify_ielr_adequacy
        return unless @automaton.algorithm == "ielr1"

        difference = ContextComparison.new(
          @grammar, [@automaton], max_contexts: @max_states, sets: @sets
        ).difference
        return unless difference

        state_id = difference.states.fetch(0)
        actual, expected = difference.actions.map { |type, production| [type, production].compact.join(" ") }
        after = [difference.entry.inspect, *difference.symbols].join(" ")
        violation(
          "V9", "$.states[#{state_id}]",
          if actual
            "#{difference.terminal} selects #{actual} after #{after}, but canonical LR(1) selects #{expected}"
          else
            "#{difference.terminal} has no target after #{after}, but canonical LR(1) has one"
          end
        )
      end

      # @rbs () -> void
      def verify_grammar_digest
        require "digest"
        actual = "sha256:#{Digest::SHA256.hexdigest(IR::Serialize.dump(@grammar))}"
        return if actual == @automaton.grammar_digest

        violation("V1", "$.grammar_digest", "digest does not match the embedded Grammar IR")
      end

      # @rbs () -> void
      def verify_item_collection
        case @automaton.algorithm
        when "slr" then compare_slr_states(reference_states(merged: true).map(&:first))
        when "lalr1" then compare_expected_states(reference_states(merged: true))
        when "lr1" then compare_expected_states(reference_states(merged: false))
        when "ielr1" then compare_ielr_states(collection_states(@grammar.starts, true))
        else violation("V1", "$.algorithm", "unsupported algorithm #{@automaton.algorithm.inspect}")
        end
      end

      # SLR lookaheads affect completed items only. The builder may retain
      # propagation lookaheads on non-completed items, but they cannot select
      # an ACTION cell and therefore are outside the SLR semantic contract.
      # @rbs (Array[Array[ReferenceCollection::item]] expected_cores) -> void
      def compare_slr_states(expected_cores)
        known = expected_cores.to_h { |core| [core, true] }
        matched_cores = [] #: Array[Array[ReferenceCollection::item]]
        @automaton.states.each do |state|
          core = verify_slr_state(state, known)
          matched_cores << core if core
        end
        return unless @strict

        return if matched_cores.sort == expected_cores.sort

        violation("V2", "$.states", "SLR state collection is incomplete or contains duplicate LR(0) cores")
      end

      # @rbs (IR::AutomatonState state, Hash[Array[ReferenceCollection::item], bool] expected_cores) ->
      #   Array[ReferenceCollection::item]?
      def verify_slr_state(state, expected_cores)
        actual_core = state.items.map do |item|
          [item.production, item.dot] #: ReferenceCollection::item
        end.uniq.sort
        unless expected_cores.key?(actual_core)
          violation("V1", state_path(state), "item core is not in the independently derived LR(0) collection")
          return
        end

        state.items.each { |item| verify_slr_lookaheads(state, item) }
        actual_core
      end

      # @rbs (IR::AutomatonState state, IR::AutomatonItem item) -> void
      def verify_slr_lookaheads(state, item)
        return unless item.dot == rhs_for(item.production).length

        expected = item.production.negative? ? [eof_id] : follow_ids(item.production)
        return if item.lookaheads == expected.sort

        violation("V3", state_path(state), "completed item #{item.production} has invalid SLR lookaheads")
      end

      # An automaton with isolated entries has one collection for each entry.
      # @rbs (merged: bool) -> Array[derived_state]
      def reference_states(merged:)
        isolated = @automaton.entry_construction == "isolated"
        entries = isolated ? @grammar.starts.map { |name| [name] } : [@grammar.starts]
        entries.flat_map { |starts| collection_states(starts, merged) }
      end

      # Automaton IR exposes every augmented production as -1, even when construction assigned one to
      # each start symbol.
      # @rbs (Array[String] starts, bool merged) -> Array[derived_state]
      def collection_states(starts, merged)
        collection = ReferenceCollection.new(
          @grammar, starts: starts, merged: merged, max_states: @max_states, max_items: @max_items, sets: @sets
        )
        cores = {} #: Hash[ReferenceCollection::Core, Array[ReferenceCollection::item]]
        cores.compare_by_identity
        collection.states.map do |state|
          core = cores[state.core] ||= state.items.map do |production, dot|
            [[production, -1].max, dot] #: ReferenceCollection::item
          end
          [core, state.lookaheads] #: derived_state
        end
      end

      # @rbs (Array[derived_state] expected_states) -> void
      def compare_expected_states(expected_states)
        expected_by_core = expected_states.group_by(&:first).transform_values do |states|
          states.to_h { |state| [state.last, state] }
        end
        matched = @automaton.states.filter_map do |state|
          actual = derived_state(state)
          expected = matching_state(actual, expected_by_core[actual.first])
          unless expected
            violation("V1", state_path(state), "item set is not a subset of an independently derived state")
            next
          end

          missing = count_missing(expected.last, actual.last)
          violation("V2", state_path(state), "item set is missing #{missing} derived items") if
            @strict && missing.positive?
          expected
        end
        return if !@strict || expected_states.tally == matched.tally

        violation("V2", "$.states", "state collection is incomplete or contains duplicate derived states")
      end

      # A canonical state can be a subset of another with the same core, so an exact match comes first.
      # @rbs (derived_state actual, Hash[Array[Integer], derived_state]? candidates) -> derived_state?
      def matching_state(actual, candidates)
        return unless candidates

        candidates[actual.last] || candidates.each_value.find { |candidate| subset?(actual, candidate) }
      end

      # @rbs (Array[Integer] expected, Array[Integer] actual) -> Integer
      def count_missing(expected, actual)
        expected.each_with_index.sum { |bits, index| count_bits(bits & ~actual.fetch(index)) }
      end

      # @rbs (Array[derived_state] expected_states) -> void
      def compare_ielr_states(expected_states)
        expected_by_core = join_by_core(expected_states)
        accepted = @automaton.states.filter_map do |state|
          actual = derived_state(state)
          expected = expected_by_core[actual.first]
          next actual if expected && subset?(actual, [actual.first, expected])

          violation("V1", state_path(state), "IELR state contains an item outside its canonical-core union")
          nil
        end
        return unless @strict

        actual_by_core = join_by_core(accepted)
        expected_by_core.each do |core, lookaheads|
          next if actual_by_core[core] == lookaheads

          violation("V2", "$.states", "IELR partitions do not cover canonical lookaheads for core #{core.inspect}")
        end
      end

      # @rbs (Array[derived_state] states) -> Hash[Array[ReferenceCollection::item], Array[Integer]]
      def join_by_core(states)
        joined = {} #: Hash[Array[ReferenceCollection::item], Array[Integer]]
        states.each do |core, lookaheads|
          known = joined[core]
          joined[core] = known ? lookaheads.each_with_index.map { |bits, index| bits | known.fetch(index) } : lookaheads
        end
        joined
      end

      # @rbs (derived_state left, derived_state right) -> bool
      def subset?(left, right)
        left.last.each_with_index.all? { |bits, index| right.last.fetch(index).allbits?(bits) }
      end

      # @rbs (Integer bits) -> Integer
      def count_bits(bits) = bits.to_s(2).count("1")

      # @rbs () -> void
      def verify_transitions_and_actions
        @automaton.states.each do |state|
          verify_transition_items(state)
          verify_state_actions(state)
        end
      end

      # @rbs (IR::AutomatonState state) -> void
      def verify_transition_items(state)
        shifted = shifted_items(state)
        (shifted.keys - state.transitions.keys).each do |symbol_id|
          violation("V1", state_path(state), "no transition on #{@grammar.symbol_by_id(symbol_id)&.name}")
        end
        state.transitions.each do |symbol_id, target_id|
          symbol = @grammar.symbol_by_id(symbol_id)
          target = @automaton.states[target_id]
          unless symbol && target
            violation("V1", state_path(state), "transition references a missing symbol or state")
            next
          end

          violation("V1", state_path(state), "no item shifts #{symbol.name}") unless shifted.key?(symbol_id)
          verify_shifted_items(state, symbol, shifted.fetch(symbol_id, []).to_h, item_lookaheads(target))
          if symbol.nonterminal? && state.gotos[symbol_id] != target_id
            violation("V1", state_path(state), "nonterminal transition #{symbol.name} has no matching goto")
          end
        end
      end

      # Only a canonical state has exactly the items of each state before it. A merged state can have more lookaheads.
      # @rbs (IR::AutomatonState state, IR::GrammarSymbol symbol, Hash[ReferenceCollection::item, Integer] shifted,
      #   Hash[ReferenceCollection::item, Integer] actual) -> void
      def verify_shifted_items(state, symbol, shifted, actual)
        missing = shifted.sum { |item, bits| count_bits(bits & ~actual.fetch(item, 0)) }
        if missing.positive?
          violation("V1", state_path(state), "transition on #{symbol.name} loses #{missing} shifted items")
        end
        return unless @automaton.algorithm == "lr1"

        added = actual.sum { |item, bits| item.last.zero? ? 0 : count_bits(bits & ~shifted.fetch(item, 0)) }
        return unless added.positive?

        violation("V1", state_path(state), "transition on #{symbol.name} adds #{added} items")
      end

      # Without a default action, a cell that nothing names is an error on both sides.
      # @rbs (IR::AutomatonState state, Hash[Integer, Array[IR::parser_action]] candidates) -> Array[IR::GrammarSymbol]
      def checked_terminals(state, candidates)
        return @grammar.terminals if state.default_action

        (state.actions.keys | candidates.keys).sort.filter_map { |id| @grammar.symbol_by_id(id) }.select(&:terminal?)
      end

      # @rbs (IR::AutomatonState state) -> void
      def verify_state_actions(state)
        candidates = action_candidates(state)
        conflict_tokens = state.conflicts.filter_map do |conflict|
          @grammar.symbol(conflict.fetch(:symbol))&.id
        end
        if state.default_action && state.default_action[:type] != :reduce
          violation("V4", state_path(state), "default action must be a reduction")
        end

        checked_terminals(state, candidates).each do |terminal|
          expected = candidates.fetch(terminal.id, []).uniq
          actual = effective_action(state, terminal.id)
          verify_terminal_action(state, terminal, expected, actual, conflict_tokens)
        end
      end

      # @rbs (IR::AutomatonState state, IR::GrammarSymbol terminal, Array[IR::parser_action] expected,
      #   IR::parser_action actual, Array[Integer] conflict_tokens) -> void
      def verify_terminal_action(state, terminal, expected, actual, conflict_tokens)
        if expected.empty?
          verify_error_cell(state, terminal, actual)
        elsif expected.one?
          verify_single_action(state, terminal, expected.fetch(0), actual)
        else
          verify_conflicted_action(state, terminal, expected, actual, conflict_tokens)
        end
      end

      # @rbs (IR::AutomatonState state, IR::GrammarSymbol terminal, IR::parser_action actual) -> void
      def verify_error_cell(state, terminal, actual)
        return if actual[:type] == :error
        return if terminal.name != "error" && actual == declared_error_reduction(state)

        violation("V4", state_path(state), "#{terminal.name} replaces an error cell with #{actual.inspect}")
      end

      # The one completed production of the last `%on_error_reduce` group that this state can reduce.
      # @rbs (IR::AutomatonState state) -> IR::reduce_action?
      def declared_error_reduction(state)
        completed = state.items.filter_map do |item|
          item.production if !item.production.negative? && item.dot == rhs_for(item.production).length
        end.uniq
        @grammar.recovery.fetch(:on_error_reduce).reverse_each do |names|
          declared = completed.select do |id|
            names.include?(@grammar.symbol_by_id(@grammar.productions.fetch(id).lhs)&.name)
          end
          next if declared.empty?

          return declared.one? ? { type: :reduce, production: declared.fetch(0) } : nil
        end
        nil
      end

      # @rbs (IR::AutomatonState state, IR::GrammarSymbol terminal, IR::parser_action expected,
      #   IR::parser_action actual) -> void
      def verify_single_action(state, terminal, expected, actual)
        return if actual == expected

        violation("V1", state_path(state),
                  "#{terminal.name} selects #{actual.inspect}, expected #{expected.inspect}")
      end

      # @rbs (IR::AutomatonState state, IR::GrammarSymbol terminal, Array[IR::parser_action] expected,
      #   IR::parser_action actual, Array[Integer] conflict_tokens) -> void
      def verify_conflicted_action(state, terminal, expected, actual, conflict_tokens)
        unless expected.include?(actual) || actual[:type] == :error
          violation("V8", state_path(state), "#{terminal.name} selects an action outside its candidates")
        end
        return if conflict_tokens.include?(terminal.id)

        violation("V8", state_path(state), "#{terminal.name} has multiple actions without a declared resolver")
      end

      # @rbs () -> void
      def verify_table_formats
        plain = Tables.build(@automaton, format: :plain)
        compact = Tables.build(@automaton, format: :compact)
        differing = {
          "ACTION rows" => differing_rows(table_rows(plain.actions), table_rows(compact.actions)),
          "GOTO rows" => differing_rows(table_rows(plain.gotos), table_rows(compact.gotos)),
          "default actions" => differing_rows(plain.default_actions, compact.default_actions)
        }
        @automaton.states.each do |state|
          differing.each do |part, rows|
            violation(@strict ? "V5" : "V4", state_path(state), "plain/compact #{part} differ") if rows[state.id]
          end
        end
      rescue StandardError => e
        violation(@strict ? "V5" : "V4", "$.states", "table transformation failed: #{e.message}")
      end

      # @rbs (Array[untyped] left, Array[untyped] right) -> Hash[Integer, bool]
      def differing_rows(left, right)
        [left.length, right.length].max.to_i.times.reject { |row| left[row] == right[row] }.to_h { |row| [row, true] }
      end

      # @rbs (Tables::action_table | Tables::goto_table table) -> Array[Hash[Integer, untyped]]
      def table_rows(table)
        return table if table.is_a?(Array)

        rows = Array.new(table.row_count) { {} } #: Array[Hash[Integer, untyped]]
        table.checks.each_with_index do |row, index|
          rows.fetch(row)[index - table.offsets.fetch(row)] = table.values[index] if row
        end
        rows
      end

      # @rbs () -> void
      def verify_reachability_and_productivity
        reachable = reachable_states
        @automaton.states.each do |state|
          unless reachable.include?(state.id)
            violation("V6", state_path(state),
                      "state is unreachable from every entry")
          end
        end

        productive = productive_nonterminals
        @grammar.nonterminals.each do |symbol|
          unless productive.include?(symbol.id)
            violation("V6", "$.grammar.symbols[#{symbol.id}]",
                      "nonterminal #{symbol.name} derives no terminal sentence")
          end
        end
      end

      # @rbs () -> void
      def verify_epsilon_termination
        states = @automaton.states.select { |state| epsilon_reduction?(state) }
        @grammar.terminals.each do |terminal|
          edges = {} #: Hash[Integer, Integer]
          states.each do |state|
            action = effective_action(state, terminal.id)
            next unless action[:type] == :reduce

            production = @grammar.productions[action.fetch(:production)]
            next unless production&.rhs&.empty?

            target = state.gotos[production.lhs]
            edges[state.id] = target if target
          end
          next unless directed_cycle?(edges)

          violation("V7", "$.states", "epsilon reductions can cycle without consuming #{terminal.name}")
        end
      end

      # @rbs (IR::AutomatonState state) -> bool
      def epsilon_reduction?(state)
        [state.default_action, *state.actions.values].any? do |action|
          action && action[:type] == :reduce && @grammar.productions[action.fetch(:production)]&.rhs&.empty?
        end
      end

      # @rbs () -> void
      def verify_conflict_determinism
        @automaton.states.reject { |state| state.conflicts.empty? }.each do |state|
          candidates = action_candidates(state)
          state.conflicts.group_by { |conflict| conflict.fetch(:symbol) }.each do |symbol, conflicts|
            if conflicts.map { |conflict| conflict.fetch(:type).to_sym }.uniq.length < conflicts.length
              violation("V8", state_path(state), "#{symbol} has more than one declared resolver")
            end
            if conflicts.all? { |conflict| complete_resolver?(conflict) }
              verify_conflict_resolution(state, conflicts, candidates)
            else
              violation("V8", state_path(state), "#{symbol} has an incomplete resolver")
            end
          end
        end
      end

      # @rbs (IR::conflict conflict) -> bool
      def complete_resolver?(conflict)
        resolution = conflict[:resolution]
        !resolution.nil? && resolution.key?(:by) && resolution.key?(:chose)
      end

      # A cell can have a reduce/reduce and a shift/reduce resolver. The first then supplies the reduction of the
      # second, which chooses the ACTION.
      # @rbs (IR::AutomatonState state, Array[IR::conflict] conflicts,
      #   Hash[Integer, Array[IR::parser_action]] candidates) -> void
      def verify_conflict_resolution(state, conflicts, candidates)
        terminal = @grammar.symbol(conflicts.fetch(0).fetch(:symbol))
        unless terminal&.terminal?
          violation("V8", state_path(state), "resolver references a missing terminal")
          return
        end

        verify_named_actions(state, terminal, conflicts, candidates.fetch(terminal.id, []).uniq)
        ordered = conflicts.sort_by { |conflict| conflict.fetch(:type).to_s }
        first = ordered.fetch(0)
        last = ordered.fetch(-1)
        choice = resolved_conflict_action(state, last)
        unless first.equal?(last) || conflict_candidates(state, last).include?(resolved_conflict_action(state, first))
          violation("V8", state_path(state), "#{terminal.name} resolvers disagree about the reduction")
        end
        return if choice && effective_action(state, terminal.id) == choice

        violation("V8", state_path(state), "#{terminal.name} resolver choice does not match the ACTION cell")
      end

      # @rbs (IR::AutomatonState state, IR::GrammarSymbol terminal, Array[IR::conflict] conflicts,
      #   Array[IR::parser_action] candidates) -> void
      def verify_named_actions(state, terminal, conflicts, candidates)
        named = conflicts.flat_map { |conflict| conflict_candidates(state, conflict) }
        if (named - candidates).any?
          violation("V8", state_path(state), "#{terminal.name} resolver names actions outside the cell")
        elsif (candidates - named).any?
          violation("V8", state_path(state), "#{terminal.name} resolver omits actions of the cell")
        end
      end

      # @rbs (IR::AutomatonState state, IR::conflict conflict) -> Array[IR::parser_action]
      def conflict_candidates(state, conflict)
        if conflict.fetch(:type).to_sym == :shift_reduce
          shift_reduce = conflict #: IR::shift_reduce_conflict
          [
            shift_candidate(state, shift_reduce),
            { type: :reduce, production: shift_reduce.fetch(:reduce) }
          ]
        else
          reduce_reduce = conflict #: IR::reduce_reduce_conflict
          reduce_reduce.fetch(:reductions).map { |production| { type: :reduce, production: production } }
        end
      end

      # No state shifts `$eof`, so a conflict on it is between accepting in this state and reducing.
      # @rbs (IR::AutomatonState state, IR::shift_reduce_conflict conflict) -> IR::parser_action
      def shift_candidate(state, conflict)
        target = conflict.fetch(:shift_to)
        return { type: :accept } if conflict.fetch(:symbol) == "$eof" && target == state.id #: IR::accept_action

        { type: :shift, state: target } #: IR::shift_action
      end

      # @rbs (IR::AutomatonState state, IR::conflict conflict) -> IR::parser_action?
      def resolved_conflict_action(state, conflict)
        chosen = conflict.fetch(:resolution).fetch(:chose)
        return { type: :reduce, production: chosen } if chosen.is_a?(Integer) #: IR::reduce_action

        shift_reduce = conflict #: IR::shift_reduce_conflict
        case chosen.to_sym
        when :shift then shift_candidate(state, shift_reduce)
        when :reduce then { type: :reduce, production: shift_reduce.fetch(:reduce) }
        when :error then ERROR_ACTION
        end
      end

      # @rbs (IR::AutomatonState state) -> Hash[Integer, Array[IR::parser_action]]
      def action_candidates(state)
        candidates = Hash.new { |hash, key| hash[key] = [] } #: Hash[Integer, Array[IR::parser_action]]
        state.transitions.each do |symbol_id, target|
          symbol = @grammar.symbol_by_id(symbol_id)
          candidates[symbol_id] << { type: :shift, state: target } if symbol&.terminal?
        end
        state.items.each do |item|
          next unless item.dot == rhs_for(item.production).length

          item.lookaheads.each do |lookahead|
            action = if item.production.negative?
                       { type: :accept } #: IR::accept_action
                     else
                       { type: :reduce, production: item.production } #: IR::reduce_action
                     end
            candidates[lookahead] << action
          end
        end
        candidates
      end

      # The items that each transition must carry to its target.
      # @rbs (IR::AutomatonState state) -> Hash[Integer, Array[[ReferenceCollection::item, Integer]]]
      def shifted_items(state)
        shifted = {} #: Hash[Integer, Array[[ReferenceCollection::item, Integer]]]
        item_lookaheads(state).each do |(production, dot), bits|
          symbol_ids = production.negative? && dot.zero? ? entry_symbol_ids(state) : [rhs_for(production)[dot]].compact
          symbol_ids.each { |symbol_id| (shifted[symbol_id] ||= []) << [[production, dot + 1], bits] }
        end
        shifted
      end

      # @rbs (IR::AutomatonState state, Integer terminal_id) -> IR::parser_action
      def effective_action(state, terminal_id)
        state.actions.fetch(terminal_id, state.default_action || ERROR_ACTION)
      end

      # @rbs () -> Set[Integer]
      def reachable_states
        found = Set.new
        queue = @automaton.entry_states.values.dup
        until queue.empty?
          id = queue.shift
          next if found.include?(id)

          found << id
          state = @automaton.states[id]
          next unless state

          queue.concat(state.transitions.values)
          queue.concat(state.gotos.values)
          state.actions.each_value { |action| queue << action[:state] if action[:type] == :shift }
        end
        found
      end

      # @rbs () -> Set[Integer]
      def productive_nonterminals
        productive = Set.new
        pending = @grammar.productions.dup
        loop do
          changed = false
          pending.delete_if do |production|
            ready = production.rhs.all? do |id|
              symbol = @grammar.symbol_by_id(id)
              symbol&.terminal? || productive.include?(id)
            end
            productive << production.lhs if ready
            changed ||= ready
            ready
          end
          break unless changed
        end
        productive
      end

      # @rbs (Hash[Integer, Integer] edges) -> bool
      def directed_cycle?(edges)
        edges.each_key do |start|
          seen = Set.new
          cursor = start
          while cursor && edges.key?(cursor)
            return true if seen.include?(cursor)

            seen << cursor
            cursor = edges[cursor]
          end
        end
        false
      end

      # The lookahead bits of each submitted item. An item without lookaheads selects nothing and is left out.
      # @rbs (IR::AutomatonState state) -> Hash[ReferenceCollection::item, Integer]
      def item_lookaheads(state)
        known = @item_lookaheads[state]
        return known if known

        result = {} #: Hash[ReferenceCollection::item, Integer]
        state.items.each do |item|
          next if item.lookaheads.empty?

          core, bits = (@item_bits[item] ||= item_bits(item))
          result[core] = result.fetch(core, 0) | bits
        end
        @item_lookaheads[state] = result
      end

      # @rbs (IR::AutomatonItem item) -> [ReferenceCollection::item, Integer]
      def item_bits(item)
        core = [item.production, item.dot] #: ReferenceCollection::item
        [core, item.lookaheads.reduce(0) { |bits, id| bits | (1 << id) }]
      end

      # @rbs (IR::AutomatonState state) -> derived_state
      def derived_state(state)
        items = item_lookaheads(state).sort_by(&:first)
        [items.map(&:first), items.map(&:last)]
      end

      # @rbs (Integer production_id) -> Array[Integer]
      def follow_ids(production_id)
        production = @grammar.productions.fetch(production_id)
        names = @sets.follow(production.lhs)
        names.map { |name| @grammar.symbol(name)&.id }.compact
      end

      # @rbs (Integer production_id) -> Array[Integer]
      def rhs_for(production_id)
        return [start_symbol(production_id).id] if production_id.negative?

        production = @grammar.productions[production_id]
        production&.rhs || []
      end

      # @rbs (Integer production_id) -> IR::GrammarSymbol
      def start_symbol(production_id)
        name = @grammar.starts.fetch(-production_id - 1)
        @grammar.symbol(name) || raise(Ibex::Error, "(verify):1:1: missing start symbol #{name}")
      end

      # @rbs () -> Integer
      def eof_id
        @grammar.symbol("$eof")&.id || raise(Ibex::Error, "(verify):1:1: grammar has no $eof terminal")
      end

      # @rbs (IR::AutomatonState state) -> Array[Integer]
      def entry_symbol_ids(state)
        @automaton.entry_states.filter_map { |name, id| @grammar.symbol(name)&.id if id == state.id }
      end

      # @rbs (String id, String location, String message) -> void
      def violation(id, location, message)
        @violations << Violation.new(id: id, location: location, message: message).freeze
      end

      # @rbs (IR::AutomatonState state) -> String
      def state_path(state) = "$.states[#{state.id}]"
    end
    # rubocop:enable Metrics/ClassLength
  end
end
