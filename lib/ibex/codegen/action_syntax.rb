# frozen_string_literal: true
# rbs_inline: enabled

module Ibex
  module Codegen
    # Finds semantic actions that Ruby cannot parse, before the generated file is loaded.
    module ActionSyntax
      # @rbs (IR::Grammar grammar) -> Array[IR::grammar_warning]
      def self.warnings(grammar)
        require "ripper"
        parameters = grammar.parser_parameters.map { |parameter| parameter[:name] }
        sources = grammar.productions.filter_map(&:action).flat_map { |action| action_sources(action) }
        invalid = sources.uniq.reject { |code, _location, names| valid?(code, names + parameters) }
        invalid.map { |_code, location, _names| { type: :invalid_action, loc: location } }
      end

      # An action that inlining composed keeps the code of each original action.
      # @rbs (IR::Action action) -> Array[[String, IR::location, Array[String]]]
      def self.action_sources(action)
        plan = action.composition&.dig(:plan)
        return [[action.code, action.location, reference_names(action.named_refs)]] unless plan

        plan.fetch(:steps).filter_map do |step|
          code = step[:code]
          [code, step[:loc], reference_names(step[:named_refs])] if code
        end
      end
      private_class_method :action_sources

      # @rbs (Array[IR::named_ref] references) -> Array[String]
      def self.reference_names(references)
        references.map { |reference| reference[:name] }
      end
      private_class_method :reference_names

      # Ruby reads `name /2` as a division only if `name` is a local variable.
      # @rbs (String code, Array[String] names) -> bool
      def self.valid?(code, names)
        locals = (%w[val _values result] + names).uniq.join(", ")
        body = code.gsub(/@(?:\$|\d+)/) { |reference| "_" * reference.length }
        !Object.const_get(:Ripper).__send__(:sexp, "def _(#{locals})\n#{body}\nend").nil?
      end
      private_class_method :valid?
    end
  end
end
