# frozen_string_literal: true
# rbs_inline: enabled

require_relative "../lalr"

module Ibex
  module Codegen
    # @rbs!
    #   type ambiguity_search = {
    #     max_tokens: Integer,
    #     max_configurations: Integer
    #   }
    #   type ambiguity_summary = {
    #     conflicts: Integer,
    #     ambiguous: Integer,
    #     not_found: Integer,
    #     configuration_budget_exhausted: Integer
    #   }
    #   type ambiguity_check = {
    #     state: Integer,
    #     type: String,
    #     token: String,
    #     result: String,
    #     sentence: Array[String],
    #     lookahead_index: Integer?,
    #     interpretations: Array[IR::interpretation],
    #     explored_configurations: Integer,
    #     configuration_budget_exhausted: bool
    #   }
    #   type ambiguity_document = {
    #     ibex_check: String,
    #     schema_version: Integer,
    #     algorithm: String,
    #     ?unresolved: bool,
    #     search: ambiguity_search,
    #     status: String,
    #     summary: ambiguity_summary,
    #     conflicts: Array[ambiguity_check]
    #   }

    # Renders a bounded ambiguity search over every parser conflict.
    class Ambiguity
      SCHEMA_VERSION = 1 #: Integer

      # @rbs @automaton: IR::Automaton
      # @rbs @grammar: IR::Grammar
      # @rbs @max_tokens: Integer
      # @rbs @max_configurations: Integer
      # @rbs @checks: Array[ambiguity_check]
      # @rbs @unresolved: bool

      # @rbs (IR::Automaton automaton, ?unresolved: bool, ?max_tokens: Integer, ?max_configurations: Integer) -> void
      def initialize(
        automaton,
        unresolved: false,
        max_tokens: LALR::Counterexample::DEFAULT_MAX_TOKENS,
        max_configurations: LALR::Counterexample::DEFAULT_MAX_CONFIGURATIONS
      )
        LALR::ConflictSearchLimits.validate!(
          max_tokens: max_tokens, max_configurations: max_configurations
        )
        @automaton = automaton
        @grammar = automaton.grammar
        @unresolved = unresolved
        @max_tokens = max_tokens
        @max_configurations = max_configurations
        @checks = check_conflicts
      end

      # @rbs () -> Integer
      def exit_status
        return 1 if status == "ambiguous"
        return 2 if status == "inconclusive"

        0
      end

      # @rbs () -> ambiguity_document
      def to_h
        document = {
          ibex_check: "ambiguity",
          schema_version: SCHEMA_VERSION,
          algorithm: @automaton.algorithm,
          search: { max_tokens: @max_tokens, max_configurations: @max_configurations },
          status: status,
          summary: summary,
          conflicts: @checks
        } #: ambiguity_document
        document[:unresolved] = true if @unresolved
        document
      end

      # @rbs () -> String
      def render_text
        counts = summary
        lines = [
          "Ibex ambiguity check v#{SCHEMA_VERSION}",
          "Algorithm: #{@automaton.algorithm}",
          "Search budget: #{@max_tokens} tokens, #{@max_configurations} configurations per conflict",
          "Result: #{status}",
          "Conflicts: #{counts.fetch(:conflicts)}, ambiguous: #{counts.fetch(:ambiguous)}, " \
          "exhausted: #{counts.fetch(:configuration_budget_exhausted)}"
        ]
        lines.insert(2, "Conflict selector: unresolved") if @unresolved
        @checks.each_with_index { |check, index| append_check(lines, check, index + 1) }
        "#{lines.join("\n")}\n"
      end

      private

      # @rbs () -> String
      def status
        return "ambiguous" if @checks.any? { |check| check.fetch(:result) == "ambiguous" }
        return "inconclusive" if @checks.any? { |check| check.fetch(:configuration_budget_exhausted) }

        "no_ambiguity_found_within_bounds"
      end

      # @rbs () -> ambiguity_summary
      def summary
        {
          conflicts: @checks.length,
          ambiguous: @checks.count { |check| check.fetch(:result) == "ambiguous" },
          not_found: @checks.count { |check| check.fetch(:result) == "not_found" },
          configuration_budget_exhausted: @checks.count do |check|
            check.fetch(:configuration_budget_exhausted)
          end
        }
      end

      # @rbs () -> Array[ambiguity_check]
      def check_conflicts
        prefix_spaces = {} #: Hash[[Array[Integer], bool], LALR::ConflictSearch::PrefixSpace]
        @automaton.states.flat_map do |state|
          conflicts = state.conflicts
          conflicts = conflicts.select { |conflict| LALR::ConflictResolver.unresolved?(conflict) } if @unresolved
          conflicts.map { |conflict| check_conflict(state, conflict, prefix_spaces) }
        end
      end

      # @rbs (IR::AutomatonState state, IR::conflict conflict,
      #   Hash[[Array[Integer], bool], LALR::ConflictSearch::PrefixSpace] prefix_spaces) -> ambiguity_check
      def check_conflict(state, conflict, prefix_spaces)
        search = LALR::ConflictSearch.new(
          @automaton, state, conflict,
          max_tokens: @max_tokens, max_configurations: @max_configurations, prefix_spaces: prefix_spaces,
          other_reductions: other_reductions(state, conflict)
        )
        outcome = search.call
        result = outcome[:result]
        {
          state: state.id,
          type: conflict.fetch(:type).to_s,
          token: conflict.fetch(:symbol),
          result: outcome[:status] == :found ? "ambiguous" : "not_found",
          sentence: result ? symbol_names(result.fetch(:sentence_ids)) : [],
          lookahead_index: result&.fetch(:lookahead_index),
          interpretations: result ? result.fetch(:interpretations) : [],
          explored_configurations: outcome.fetch(:explored),
          configuration_budget_exhausted: outcome.fetch(:exhausted)
        }
      end

      # The reductions that the shift of this conflict also competes with. A separate reduce/reduce conflict holds them.
      # @rbs (IR::AutomatonState state, IR::conflict conflict) -> Array[Integer]
      def other_reductions(state, conflict)
        return [] unless conflict[:type] == :shift_reduce

        shift_reduce = conflict #: IR::shift_reduce_conflict
        rivals = state.conflicts.flat_map do |other|
          next [] unless other[:type] == :reduce_reduce && other[:symbol] == conflict[:symbol]

          reduce_reduce = other #: IR::reduce_reduce_conflict
          reduce_reduce[:reductions]
        end
        rivals.uniq - [shift_reduce[:reduce]]
      end

      # @rbs (Array[Integer] ids) -> Array[String]
      def symbol_names(ids)
        ids.map do |id|
          symbol = @grammar.symbol_by_id(id) || raise(Ibex::Error, "missing grammar symbol id #{id}")
          symbol.display_name || symbol.name
        end
      end

      # @rbs (Array[String] lines, ambiguity_check check, Integer number) -> void
      def append_check(lines, check, number)
        lines << ""
        lines << "#{number}. State #{check.fetch(:state)}, #{check.fetch(:type)}, token #{check.fetch(:token)}"
        lines << "   Result: #{check.fetch(:result)}"
        sentence = check.fetch(:sentence)
        lines << "   Sentence: #{sentence.join(' ')}" unless sentence.empty?
        lines << "   Explored configurations: #{check.fetch(:explored_configurations)}"
        return unless check.fetch(:configuration_budget_exhausted)

        lines << "   Configuration budget exhausted before a counterexample was found."
      end
    end
  end
end
