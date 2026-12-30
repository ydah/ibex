# frozen_string_literal: true
# rbs_inline: enabled

require_relative "lexer_checks"

module Ibex
  module Codegen
    # Finds semantic actions and user code that Ruby cannot parse, before the generated file is loaded.
    module ActionSyntax
      # @rbs (IR::Grammar grammar) -> Array[IR::grammar_warning]
      def self.warnings(grammar)
        require "ripper"
        parameters = grammar.parser_parameters.map { |parameter| parameter[:name] }
        sources = grammar.productions.filter_map(&:action).flat_map { |action| action_sources(action) }
        sources += LexerChecks.sources(grammar)
        printers = grammar.value_printers.map do |printer|
          [printer[:code], printer[:loc], ["value"]] #: LexerChecks::source
        end
        invalid = (sources + printers).uniq.reject { |code, _location, names| valid?(code, names + parameters) }
        warnings = invalid.map do |_code, location, _names|
          { type: :invalid_action, loc: location }
        end #: Array[IR::grammar_warning]
        warnings + LexerChecks.warnings(grammar, sources) + user_code_warnings(grammar)
      end

      # The header can open a module that the footer closes, so only the whole code decides.
      # @rbs (IR::Grammar grammar) -> Array[IR::grammar_warning]
      def self.user_code_warnings(grammar)
        code = grammar.user_code
        header = code["header"].to_s
        parser_class = "class Parser\n#{code['inner']}\nend\n"
        return [] if ruby?("#{header}\n#{parser_class}#{code['footer']}")

        name = if !ruby?(parser_class) then "inner"
               elsif ruby?(header) then "footer"
               else "header"
               end
        [{ type: :invalid_user_code, symbol: name, loc: grammar.user_code_chunks[name]&.first&.location }]
      end
      private_class_method :user_code_warnings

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
        ruby?("def _(#{locals})\n#{body}\nend")
      end
      private_class_method :valid?

      # @rbs (String source) -> bool
      def self.ruby?(source)
        !Object.const_get(:Ripper).__send__(:sexp, source).nil?
      end
      private_class_method :ruby?
    end
  end
end
