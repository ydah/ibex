# frozen_string_literal: true

module Ibex
  module LALR
    # Searches the parser state space for one input accepted through both sides of a conflict.
    # rubocop:disable Metrics/ClassLength -- inline type contracts make the focused search implementation longer.
    class ConflictSearch
      include ConflictSearchLimits

      DEFAULT_MAX_TOKENS = ConflictSearchLimits::DEFAULT_MAX_TOKENS #: Integer
      DEFAULT_MAX_CONFIGURATIONS = ConflictSearchLimits::DEFAULT_MAX_CONFIGURATIONS #: Integer

      # The top of one parser stack. A stack shares the entries below its top, so its height does not make a step
      # slower. Two stacks have the same `id` if they have the same states.
      class Configuration
        attr_reader :id #: Integer
        attr_reader :state #: Integer
        attr_reader :below #: Configuration?
        attr_reader :node #: derivation_node?
        attr_reader :height #: Integer

        # @rbs (Integer id, Integer state, ?below: Configuration?, ?node: derivation_node?) -> void
        def initialize(id, state, below: nil, node: nil)
          @id = id
          @state = state
          @below = below
          @node = node
          @height = below ? below.height + 1 : 1
          freeze
        end
      end

      # Only this many prefixes keep their `reached` states, so that a long search does not fill the memory.
      REACHED_PREFIXES = 1_000 #: Integer

      # Viable prefixes in breadth-first order. They do not depend on the conflict, so searches over one automaton
      # share them; `costs` records how many configurations each expansion explored. `reached` records the same number
      # and the states that each prefix reaches before it shifts a token, for each token.
      PrefixSpace = Struct.new(
        :queue, #: Array[[Configuration, Array[Integer]]]
        :visited, #: Hash[Integer, bool]
        :costs, #: Array[Integer]
        :actions, #: Hash[Integer, Hash[Integer, Array[IR::parser_action]]]
        :stack_ids, #: Hash[Integer, Integer]
        :last_stack_id, #: Integer
        :input_tokens, #: Array[Integer]
        :reached, #: Hash[Integer, Hash[Integer, [Integer, Array[Integer]]]]
        keyword_init: true
      )

      # @rbs @automaton: IR::Automaton
      # @rbs @grammar: IR::Grammar
      # @rbs @state: IR::AutomatonState
      # @rbs @conflict: IR::conflict
      # @rbs @lookahead: Integer?
      # @rbs @max_tokens: Integer
      # @rbs @max_configurations: Integer
      # @rbs @explored: Integer
      # @rbs @input_tokens: Array[Integer]
      # @rbs @prefixes: PrefixSpace
      # @rbs @stack_ids: Hash[Integer, Integer]
      # @rbs @action_pairs: Array[[IR::parser_action, IR::parser_action]]

      attr_reader :explored #: Integer

      # A shift/reduce conflict names one reduction. `other_reductions` are the others of the same state and token.
      # @rbs (IR::Automaton automaton, IR::AutomatonState state, IR::conflict conflict,
      #   ?max_tokens: Integer, ?max_configurations: Integer,
      #   ?prefix_spaces: Hash[[Array[Integer], bool], PrefixSpace], ?other_reductions: Array[Integer]) -> void
      def initialize(automaton, state, conflict, max_tokens: DEFAULT_MAX_TOKENS,
                     max_configurations: DEFAULT_MAX_CONFIGURATIONS, prefix_spaces: {}, other_reductions: [])
        ConflictSearchLimits.validate!(max_tokens: max_tokens, max_configurations: max_configurations)
        @automaton = automaton
        @grammar = automaton.grammar
        @state = state
        @conflict = conflict
        @lookahead = @grammar.symbol(conflict[:symbol])&.id
        @max_tokens = max_tokens
        @max_configurations = max_configurations
        @explored = 0
        @stack_ids = {} #: Hash[Integer, Integer]
        @action_pairs = action_pairs(other_reductions)
        entries = conflict[:entries] || [@grammar.start]
        initial_states = entries.map { |entry| automaton.entry_states.fetch(entry) }
        # An `$eof` lookahead leaves room for one more prefix token.
        @prefixes = prefix_spaces[[initial_states, conflict[:symbol] == "$eof"]] ||=
          initial_prefixes(initial_states)
        @input_tokens = @prefixes.input_tokens
      end

      # @rbs () -> search_outcome
      def call
        return outcome(:not_found) unless @lookahead

        cursor = 0
        until cursor == @prefixes.queue.length || exhausted?
          current, prefix = @prefixes.queue.fetch(cursor)
          conflict_configurations(cursor, current).each do |candidate|
            result = unify_from(candidate, prefix)
            return outcome(:found, result) if result
          end
          expand_prefix(cursor, current, prefix)
          cursor += 1
        end
        outcome(exhausted? ? :exhausted : :not_found)
      end

      # @rbs () -> bool
      def exhausted? = @explored >= @max_configurations

      private

      # @rbs (:found | :not_found | :exhausted status, ?search_result? result) -> search_outcome
      def outcome(status, result = nil)
        {
          status: status,
          result: result,
          explored: @explored,
          exhausted: status == :exhausted,
          bounds: { max_tokens: @max_tokens, max_configurations: @max_configurations }
        }
      end

      # @rbs (Integer cursor, Configuration current) -> Array[Configuration]
      def conflict_configurations(cursor, current)
        reached = @prefixes.reached[required_lookahead] ||= {}
        cost, states = reached[cursor]
        if cost && states && !states.include?(@state.id)
          @explored = [@explored + cost, @max_configurations].min
          return []
        end

        explored = @explored
        visited = {} #: Hash[Integer, Integer]
        candidates = advance(current, required_lookahead, stop_at: @state.id, visited: visited)
                     .filter_map { |status, candidate| candidate if status == :conflict }
        if candidates.empty? && !exhausted? && cursor < REACHED_PREFIXES
          reached[cursor] = [@explored - explored, visited.values.uniq]
        end
        candidates
      end

      # @rbs (Array[Integer] initial_states) -> PrefixSpace
      def initial_prefixes(initial_states)
        stack_ids = initial_states.uniq.each.with_index(1).to_h
        queue = initial_states.map do |state|
          [Configuration.new(stack_ids.fetch(state), state), Array.new(0)] #: [Configuration, Array[Integer]]
        end
        visited = stack_ids.values.to_h { |id| [id, true] }
        PrefixSpace.new(queue: queue, visited: visited, costs: [], actions: {}, stack_ids: stack_ids,
                        last_stack_id: stack_ids.length, reached: {},
                        input_tokens: @grammar.terminals.reject(&:reserved).sort_by(&:name).map(&:id))
      end

      # An expansion runs against a whole budget. One that exhausts it ends every search that reaches it.
      # @rbs (Integer cursor, Configuration current, Array[Integer] prefix) -> void
      def expand_prefix(cursor, current, prefix)
        explored = @explored
        cost = @prefixes.costs[cursor] ||= begin
          @explored = 0
          @stack_ids = @prefixes.stack_ids
          enqueue_prefixes(current, prefix)
          @stack_ids = {}
          @explored
        end
        @explored = [explored + cost, @max_configurations].min
      end

      # @rbs (Configuration current, Array[Integer] prefix) -> void
      def enqueue_prefixes(current, prefix)
        return unless room_for_token?(prefix, [])

        @input_tokens.each do |token_id|
          advance(current, token_id).each do |status, candidate|
            next unless status == :shifted
            next if @prefixes.visited[candidate.id]

            @prefixes.visited[candidate.id] = true
            @prefixes.queue << [candidate, prefix + [token_id]]
          end
        end
      end

      # @rbs (Configuration current, Array[Integer] prefix) -> search_result?
      def unify_from(current, prefix)
        return unless within_token_budget?(prefix, [])

        @action_pairs.each do |left_action, right_action|
          left_results = advance(current, required_lookahead, forced_action: left_action)
          right_results = advance(current, required_lookahead, forced_action: right_action)
          each_pair(left_results, right_results) do |left, right|
            result = search_common_suffix(left, right, prefix, left_action, right_action)
            return result if result
            # Without configurations, only a pair that is already accepted can give a result.
            break if exhausted? && !required_lookahead.zero?
          end
        end
        nil
      end

      # @rbs (Array[Integer] other_reductions) -> Array[[IR::parser_action, IR::parser_action]]
      def action_pairs(other_reductions)
        actions = actions_from(@conflict)
        pairs = actions.combination(2).to_a #: Array[[IR::parser_action, IR::parser_action]]
        pairs + other_reductions.map do |production|
          [actions.fetch(0), { type: :reduce, production: production }] #: [IR::parser_action, IR::parser_action]
        end
      end

      # @rbs (search_entry left, search_entry right, Array[Integer] prefix, IR::parser_action left_action,
      #   IR::parser_action right_action) -> search_result?
      def search_common_suffix(left, right, prefix, left_action, right_action)
        return accepted_result(prefix, [], left, right, left_action, right_action) if accepted_pair?(left, right)
        return if exhausted? || !shifted_pair?(left, right)

        queue = [[left.last, right.last, Array.new(0)]] #: Array[[Configuration, Configuration, Array[Integer]]]
        visited = { pair_key(left.last, right.last) => true }
        until queue.empty? || exhausted?
          left_config, right_config, suffix = queue.shift
          accepted = accept_with_eof(left_config, right_config)
          return accepted_result(prefix, suffix, accepted[0], accepted[1], left_action, right_action) if accepted
          next unless room_for_token?(prefix, suffix)

          enqueue_suffixes(queue, visited, left_config, right_config, suffix)
        end
        nil
      end

      # @rbs (Configuration left_config, Configuration right_config) -> [search_entry, search_entry]?
      def accept_with_eof(left_config, right_config)
        left = advance(left_config, 0).find { |entry| entry.first == :accepted }
        right = advance(right_config, 0).find { |entry| entry.first == :accepted }
        [left, right] if left && right
      end

      # @rbs (Array[[Configuration, Configuration, Array[Integer]]] queue,
      #   Hash[[Integer, Integer], bool] visited, Configuration left_config,
      #   Configuration right_config, Array[Integer] suffix) -> void
      def enqueue_suffixes(queue, visited, left_config, right_config, suffix)
        @input_tokens.each do |token_id|
          left = shifted_results(left_config, token_id)
          right = shifted_results(right_config, token_id)
          each_pair(left, right) do |left_candidate, right_candidate|
            # Each queued pair costs at least one configuration, so the budget never reaches a later pair.
            break if queue.length >= @max_configurations - @explored

            key = pair_key(left_candidate, right_candidate)
            next if visited[key]

            visited[key] = true
            queue << [left_candidate, right_candidate, suffix + [token_id]]
          end
        end
      end

      # Both sides can have thousands of results, so this does not build an array of the pairs.
      # @rbs [T] (Array[T] left, Array[T] right) { (T, T) -> void } -> void
      def each_pair(left, right)
        left.each { |candidate| right.each { |other| yield candidate, other } }
      end

      # @rbs (Configuration current, Integer token_id) -> Array[Configuration]
      def shifted_results(current, token_id)
        if actions_for(current.state, token_id).empty?
          count_configuration unless exhausted?
          return []
        end

        advance(current, token_id)
          .filter_map { |status, candidate| candidate if status == :shifted }
      end

      # @rbs (Array[Integer] prefix, Array[Integer] suffix, search_entry left, search_entry right,
      #   IR::parser_action left_action, IR::parser_action right_action) -> search_result?
      def accepted_result(prefix, suffix, left, right, left_action, right_action)
        return unless within_token_budget?(prefix, suffix)

        sentence = prefix.dup
        lookahead = required_lookahead
        sentence << lookahead unless lookahead.zero?
        sentence.concat(suffix)
        { sentence_ids: sentence, lookahead_index: prefix.length,
          interpretations: [interpretation(left_action, left.last), interpretation(right_action, right.last)] }
      end

      # @rbs (IR::parser_action action, Configuration current) -> IR::interpretation
      def interpretation(action, current)
        details = { kind: action[:type], tree: current.node } #: IR::interpretation
        if action[:type] == :shift
          shift_action = action #: IR::shift_action
          details[:state] = shift_action[:state]
        elsif action[:type] == :reduce
          reduce_action = action #: IR::reduce_action
          details[:production] = reduce_action[:production]
        end
        details
      end

      # @rbs (search_entry left, search_entry right) -> bool
      def accepted_pair?(left, right)
        left.first == :accepted && right.first == :accepted
      end

      # @rbs (search_entry left, search_entry right) -> bool
      def shifted_pair?(left, right)
        left.first == :shifted && right.first == :shifted
      end

      # `visited` receives the state of each stack by its number.
      # @rbs (Configuration initial, Integer token_id, ?forced_action: IR::parser_action?, ?stop_at: Integer?,
      #   ?visited: Hash[Integer, Integer]) -> Array[search_entry]
      def advance(initial, token_id, forced_action: nil, stop_at: nil, visited: {})
        queue = [[initial, forced_action]] #: Array[[Configuration, IR::parser_action?]]
        results = [] #: Array[search_entry]
        # A cycle of empty reductions pushes at most every state once, and each useful repeat needs a later token.
        height_limit = initial.height + (@automaton.states.length * (@max_tokens + 1))
        until queue.empty? || exhausted?
          current, forced = queue.shift
          next if current.height > height_limit

          if stop_at == current.state
            results << [:conflict, current]
            next
          end

          unless forced
            next if visited[current.id]

            visited[current.id] = current.state
          end
          count_configuration
          actions = forced ? [forced] : actions_for(current.state, token_id)
          actions.each do |action|
            apply_action(results, queue, current, action, token_id)
          end
        end
        results
      end

      # @rbs (Integer state_id, Integer token_id) -> Array[IR::parser_action]
      def actions_for(state_id, token_id)
        (@prefixes.actions[state_id] ||= {})[token_id] ||= begin
          state = @automaton.states.fetch(state_id)
          actions = [state.actions[token_id] || state.default_action].compact
          token_name = symbol_name(token_id)
          state.conflicts.each do |conflict|
            actions.concat(actions_from(conflict)) if conflict[:symbol] == token_name
          end
          actions.uniq
        end
      end

      # @rbs (IR::conflict conflict) -> Array[IR::parser_action]
      def actions_from(conflict)
        case conflict[:type]
        when :shift_reduce
          shift_reduce = conflict #: IR::shift_reduce_conflict
          reduce = { type: :reduce, production: shift_reduce[:reduce] } #: IR::reduce_action
          [ConflictResolver.shift_action(shift_reduce), reduce]
        when :reduce_reduce
          reduce_reduce = conflict #: IR::reduce_reduce_conflict
          reduce_reduce[:reductions].map do |production|
            { type: :reduce, production: production } #: IR::reduce_action
          end
        else
          []
        end
      end

      # @rbs (Array[search_entry] results, Array[[Configuration, IR::parser_action?]] queue,
      #   Configuration current, IR::parser_action action, Integer token_id) -> void
      def apply_action(results, queue, current, action, token_id)
        case action[:type]
        when :shift
          shift_action = action #: IR::shift_action
          results << [:shifted, shift(current, shift_action[:state], token_id)]
        when :reduce
          reduce_action = action #: IR::reduce_action
          reduced = reduce(current, reduce_action[:production])
          queue << [reduced, nil] if reduced
        when :accept
          results << [:accepted, current]
        end
      end

      # @rbs (Configuration current, Integer state_id, Integer token_id) -> Configuration
      def shift(current, state_id, token_id)
        symbol = symbol_name(token_id)
        push(current, state_id, { symbol: symbol, token: symbol })
      end

      # @rbs (Configuration current, Integer production_id) -> Configuration?
      def reduce(current, production_id)
        production = @grammar.productions.fetch(production_id)
        base = current
        children = production.rhs.map do
          below = base.below
          node = base.node
          return nil unless below && node

          base = below
          node
        end.reverse
        target = @automaton.states.fetch(base.state).gotos[production.lhs]
        return unless target

        push(base, target, { symbol: symbol_name(production.lhs), production: production_id, children: children })
      end

      # The stacks of the prefixes keep their numbers, and those of a search last until the next prefix.
      # @rbs (Configuration below, Integer state_id, derivation_node node) -> Configuration
      def push(below, state_id, node)
        key = (below.id * @automaton.states.length) + state_id
        id = @prefixes.stack_ids[key] || @stack_ids[key]
        id ||= @stack_ids[key] = @prefixes.last_stack_id += 1
        Configuration.new(id, state_id, below: below, node: node)
      end

      # @rbs () -> Integer
      def required_lookahead
        @lookahead || raise(Ibex::Error, "missing conflict lookahead")
      end

      # @rbs (Integer id) -> String
      def symbol_name(id)
        symbol = @grammar.symbol_by_id(id) || raise(Ibex::Error, "missing grammar symbol id #{id}")
        symbol.name
      end

      # @rbs (Configuration left, Configuration right) -> [Integer, Integer]
      def pair_key(left, right) = [left.id, right.id]

      # @rbs () -> Integer
      def count_configuration = (@explored += 1)
    end
    # rubocop:enable Metrics/ClassLength
  end
end
