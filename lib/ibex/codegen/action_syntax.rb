# frozen_string_literal: true
# rbs_inline: enabled

require_relative "lexer_checks"

module Ibex
  module Codegen
    # Finds semantic actions and user code that Ruby cannot parse, before the generated file is loaded.
    module ActionSyntax
      BISON_VALUE = /\$[$1-9]/ #: Regexp
      # Ruby sets `$1` when one of these, or a constant that contains a pattern, matches in the same action.
      MATCHER = /\A(?:=~|!~|===|match|[A-Z]\w*)\z/ #: Regexp

      # @rbs (IR::Grammar grammar) -> Array[IR::grammar_warning]
      def self.warnings(grammar)
        require "ripper"
        parameters = grammar.parser_parameters.map { |parameter| parameter[:name] }
        sources = grammar.productions.filter_map(&:action).flat_map { |action| action_sources(action) }
        bison = bison_values(sources.uniq, grammar.options.fetch(:result_var, true) ? "write result" : "return it")
        sources += LexerChecks.sources(grammar)
        printers = grammar.value_printers.map do |printer|
          [printer[:code], printer[:loc], ["value"]] #: LexerChecks::source
        end
        invalid = (sources + printers).uniq.reject { |code, _location, names| valid?(code, names + parameters) }
        warnings = invalid.map do |_code, location, _names|
          { type: :invalid_action, loc: location }
        end #: Array[IR::grammar_warning]
        warnings + bison + LexerChecks.warnings(grammar, sources) + user_code_warnings(grammar)
      end

      # @rbs (Array[LexerChecks::source] sources, String result) -> Array[IR::grammar_warning]
      def self.bison_values(sources, result)
        sources.select { |code, _location, _names| code.match?(BISON_VALUE) }.flat_map do |code, location, _names|
          tokens = Object.const_get(:Ripper).__send__(:lex, code).reject { |token| token[1] == :on_sp }
          names = unmatched_groups(tokens).map { |group| "$#{group}; write val[#{group - 1}]" }
          names = ["$$; #{result}", *names] if assigned_process_id?(tokens)
          names.map { |name| { type: :bison_value, symbol: name, loc: location } }
        end
      end
      private_class_method :bison_values

      # In Ruby, `$$` is the process ID.
      # @rbs (Array[untyped] tokens) -> bool
      def self.assigned_process_id?(tokens)
        tokens.each_cons(2).any? { |name, operator| name[2] == "$$" && operator[2].match?(LexerChecks::ASSIGNMENT) }
      end
      private_class_method :assigned_process_id?

      # In Ruby, `$1` is a group of the last match.
      # @rbs (Array[untyped] tokens) -> Array[Integer]
      def self.unmatched_groups(tokens)
        return [] if tokens.any? { |token| token[1] == :on_regexp_beg || token[2].match?(MATCHER) }

        tokens.filter_map { |token| token[2][/\A\$(\d+)\z/, 1]&.to_i if token[1] == :on_backref }.uniq
      end
      private_class_method :unmatched_groups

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
