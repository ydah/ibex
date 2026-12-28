# frozen_string_literal: true
# rbs_inline: enabled

module Ibex
  module Impact
    # Checks only structured action metadata; action source remains opaque.
    class ActionImpact
      # @rbs @before: IR::Grammar
      # @rbs @after: IR::Grammar
      # @rbs @affected_names: Array[String]?
      attr_reader :findings #: Array[Hash[Symbol, Object?]]

      # @rbs (IR::Grammar before, IR::Grammar after, ?affected_names: Array[String]?) -> void
      def initialize(before, after, affected_names: nil)
        @before = before
        @after = after
        @affected_names = affected_names
        @findings = compare
        freeze
      end

      # @rbs () -> Array[Hash[Symbol, Object?]]
      def to_a
        @findings
      end

      private

      # @rbs () -> Array[Hash[Symbol, Object?]]
      def compare
        names = @after.nonterminals.map(&:name)
        names &= @affected_names if @affected_names
        names.sort.flat_map { |name| compare_rule(name) }.sort_by { |finding| finding.fetch(:production) }
      end

      # @rbs (String name) -> Array[Hash[Symbol, Object?]]
      def compare_rule(name)
        before = productions_for(@before, name)
        after = productions_for(@after, name)
        pairs = pair_productions(before, after)
        pairs += pairs.flat_map do |previous, production|
          pair_in_order(inline_actions(@before, previous), inline_actions(@after, production))
        end
        pairs.filter_map do |previous, production|
          finding_for(previous, production) if production.action && value_count(previous) != value_count(production)
        end
      end

      # @rbs (Array[IR::Production] before, Array[IR::Production] after) -> Array[[IR::Production, IR::Production]]
      def pair_productions(before, after)
        unmatched = before.dup
        pairs = pair_exact_productions(unmatched, after)
        pairs = pair_by_location(unmatched, after, pairs)
        pairs + pair_in_order(unmatched, after.reject { |production| paired?(pairs, production) })
      end

      # Alternatives that moved to other lines still correspond when none was added or removed, or by equal actions.
      # @rbs (Array[IR::Production] before, Array[IR::Production] after) -> Array[[IR::Production, IR::Production]]
      def pair_in_order(before, after)
        same_length = before.length == after.length
        rest = before.dup
        pairs = [] #: Array[[IR::Production, IR::Production]]
        after.each do |production|
          index = rest.index do |candidate|
            same_length || (candidate.action && candidate.action&.code == production.action&.code)
          end
          pairs << [rest.delete_at(index), production] if index
        end
        pairs
      end

      # @rbs (Array[[IR::Production, IR::Production]] pairs, IR::Production production) -> bool
      def paired?(pairs, production)
        pairs.any? { |_, candidate| candidate.equal?(production) }
      end

      # @rbs (Array[IR::Production] unmatched, Array[IR::Production] after) -> Array[[IR::Production, IR::Production]]
      def pair_exact_productions(unmatched, after)
        pairs = [] #: Array[[IR::Production, IR::Production]]

        after.each do |production|
          index = unmatched.index do |candidate|
            production_signature(@before, candidate) == production_signature(@after, production)
          end
          next unless index

          pairs << [unmatched.delete_at(index), production]
        end

        pairs
      end

      # @rbs (Array[IR::Production] unmatched, Array[IR::Production] after,
      #   Array[[IR::Production, IR::Production]]) -> Array[[IR::Production, IR::Production]]
      def pair_by_location(unmatched, after, pairs)
        after.each do |production|
          next if paired?(pairs, production)

          index = unmatched.index do |candidate|
            location = action_location_identity(production)
            location && location == action_location_identity(candidate)
          end
          next unless index

          pairs << [unmatched.delete_at(index), production]
        end

        pairs
      end

      # @rbs (IR::Grammar grammar, String name) -> Array[IR::Production]
      def productions_for(grammar, name)
        lhs = grammar.symbol(name)&.id
        return [] unless lhs

        grammar.productions.select { |production| production.lhs == lhs && production.origin[:kind] != :inline_action }
      end

      # @rbs (IR::Grammar grammar, IR::Production production) -> [Array[String], String?]
      def production_signature(grammar, production)
        rhs = production.rhs.map { |id| grammar.symbol_by_id(id)&.name || id.to_s }
        precedence = grammar.symbol_by_id(production.precedence_override)&.name
        [rhs, precedence]
      end

      # @rbs (IR::Production production) -> [Integer, Integer]?
      def action_location_identity(production)
        location = production.origin[:loc] || production.action&.location #: IR::location?
        return unless location

        line = location[:line]
        column = location[:column]
        return unless line && column

        [line, column]
      end

      # @rbs (IR::Grammar grammar, IR::Production production) -> Array[IR::Production]
      def inline_actions(grammar, production)
        production.rhs.flat_map do |id|
          grammar.productions.select { |other| other.lhs == id && other.origin[:kind] == :inline_action }
        end
      end

      # An action inside a rule receives the values that are to the left of it.
      # @rbs (IR::Production production) -> Integer
      def value_count(production)
        action = production.action
        action && production.origin[:kind] == :inline_action ? action.context_length : production.rhs.length
      end

      # @rbs (IR::Production before, IR::Production after) -> Hash[Symbol, Object?]
      def finding_for(before, after)
        {
          production: production_name(@after, after), severity: "medium",
          reason: "rhs_length_changed",
          context_length: { before: value_count(before), after: value_count(after) },
          loc: after.action&.location || after.origin[:loc]
        }
      end

      # @rbs (IR::Grammar grammar, IR::Production production) -> String
      def production_name(grammar, production)
        lhs = grammar.symbol_by_id(production.lhs)&.name || production.lhs.to_s
        rhs = production.rhs.map { |id| grammar.symbol_by_id(id)&.name || id.to_s }
        "#{lhs} -> #{rhs.join(' ')}"
      end
    end
  end
end
