# frozen_string_literal: true

require_relative "../ir"
require_relative "../normalize"
require_relative "../analysis"
require_relative "../lalr"
require_relative "../lalr/unreduced_productions"
require_relative "../codegen/action_syntax"
require_relative "../messages"

module Ibex
  module LSP
    # Reports what the command line reports after parsing: grammar errors, warnings, and unexpected conflicts.
    class GrammarDiagnostics
      # The tables of a larger grammar are built when it is opened or saved, not on every edit.
      LIVE_PRODUCTIONS = 500 #: Integer
      TOKENS_PER_CONFLICT = 8 #: Integer
      ERROR = 1 #: Integer
      WARNING = 2 #: Integer
      HINT = 4 #: Integer

      # @rbs (WorkspaceAnalyzer analyzer) -> void
      def initialize(analyzer)
        @analyzer = analyzer
        @structure = nil #: Array[untyped]?
        @automaton = nil #: IR::Automaton?
      end

      # @rbs (Frontend::Resolution resolution, mode: Symbol, editing: bool) -> Array[WorkspaceAnalyzer::lsp_diagnostic]
      def call(resolution, mode:, editing:)
        grammar = Normalizer.new(resolution, mode: mode).normalize
        found = warnings(grammar.warnings + Codegen::ActionSyntax.warnings(grammar), resolution)
        automaton = rebuild(grammar)
        return found if automaton.nil? && editing && grammar.productions.length > LIVE_PRODUCTIONS

        automaton ||= build(grammar)
        found + warnings(LALR::UnreducedProductions.warnings(automaton), resolution) + conflicts(automaton, resolution)
      rescue Ibex::Error => e
        e.messages.map { |message| grammar_error(message, resolution) }
      end

      private

      # @rbs (String message, Frontend::Resolution resolution) -> WorkspaceAnalyzer::lsp_diagnostic
      def grammar_error(message, resolution)
        match = message.match(/\A([^:\n]+):(\d+):(\d+): (.*)\z/m)
        return diagnostic(resolution, nil, message, "ibex.grammar", ERROR) unless match

        location = { file: match[1].to_s, line: match[2].to_i, column: match[3].to_i } #: IR::location
        diagnostic(resolution, location, match[4].to_s, "ibex.grammar", ERROR)
      end

      # @rbs (IR::Grammar grammar) -> IR::Automaton
      def build(grammar)
        values = grammar.parser_contract.configuration_values
        @structure = structure(grammar)
        @automaton = LALR::Builder.new(
          grammar, algorithm: values.fetch("parser.algorithm", :lalr),
                   entry_isolation: values["parser.entries"] == :isolated
        ).build
      end

      # The last automaton with the locations of this grammar, if only code, comments, or whitespace changed.
      # @rbs (IR::Grammar grammar) -> IR::Automaton?
      def rebuild(grammar)
        last = @automaton
        return unless last && @structure == structure(grammar)

        IR::Automaton.new(
          grammar: grammar, states: last.states, conflict_summary: last.conflict_summary, algorithm: last.algorithm,
          entry_states: last.entry_states, entry_construction: last.entry_construction
        )
      end

      # Everything that the automaton of a grammar depends on.
      # @rbs (IR::Grammar grammar) -> Array[untyped]
      def structure(grammar)
        [grammar.symbols.map { |symbol| [symbol.name, symbol.kind, symbol.precedence] },
         grammar.productions.map { |production| [production.lhs, production.rhs, production.precedence_override] },
         grammar.starts, grammar.expect, grammar.expect_rr, grammar.recovery,
         grammar.parser_contract.configuration_values.slice("parser.algorithm", "parser.entries")]
      end

      # @rbs (Array[IR::grammar_warning] found, Frontend::Resolution resolution) ->
      #   Array[WorkspaceAnalyzer::lsp_diagnostic]
      def warnings(found, resolution)
        found.map do |warning|
          type = warning[:type]
          id = type == :lexer_redos && warning[:symbol] ? "warning.lexer_redos_symbol" : "warning.#{type}"
          message = Messages.translate(id, **warning.to_h.transform_values(&:to_s))
          diagnostic(resolution, warning[:loc], message, "ibex.#{type}", type == :implicit_empty ? HINT : WARNING)
        end
      end

      # @rbs (IR::Automaton automaton, Frontend::Resolution resolution) -> Array[WorkspaceAnalyzer::lsp_diagnostic]
      def conflicts(automaton, resolution)
        summary = automaton.conflict_summary
        unexpected = [] #: Array[Symbol]
        unexpected << :shift_reduce unless summary[:expectation_met]
        unexpected << :reduce_reduce unless summary.fetch(:rr_expectation_met, summary[:rr].zero?)
        return [] if unexpected.empty?

        expectations(summary, resolution) + grouped_conflicts(automaton, unexpected).map do |(type, id, chosen), tokens|
          line = production_location(automaton, chosen)&.fetch(:line)
          message = Messages.translate("conflict.#{type}_rule", tokens: token_list(tokens), line: line)
          diagnostic(resolution, production_location(automaton, id), message, "ibex.conflict", WARNING)
        end
      end

      # The rules that lose an unresolved conflict, with the tokens on which they lose it.
      # @rbs (IR::Automaton automaton, Array[Symbol] types) -> Hash[[Symbol, Integer, Integer], Array[String]]
      def grouped_conflicts(automaton, types)
        groups = {} #: Hash[[Symbol, Integer, Integer], Array[String]]
        automaton.states.flat_map(&:conflicts).each do |conflict|
          next unless types.include?(conflict[:type]) && LALR::ConflictResolver.unresolved?(conflict)

          lost_rules(conflict).each { |id, chosen| (groups[[conflict[:type], id, chosen]] ||= []) << conflict[:symbol] }
        end
        groups
      end

      # @rbs (IR::conflict conflict) -> Array[[Integer, Integer]]
      def lost_rules(conflict)
        if conflict[:type] == :shift_reduce
          shift = conflict #: IR::shift_reduce_conflict
          return [[shift[:reduce], shift[:reduce]]]
        end

        reduce = conflict #: IR::reduce_reduce_conflict
        reductions = reduce[:reductions]
        reductions.drop(1).map { |id| [id, reductions.fetch(0)] }
      end

      # @rbs (IR::Automaton automaton, Integer id) -> IR::location?
      def production_location(automaton, id)
        automaton.grammar.productions.fetch(id).origin[:loc] #: IR::location?
      end

      # A grammar that declares how many conflicts it expects also needs the number that it has.
      # @rbs (IR::conflict_summary summary, Frontend::Resolution resolution) ->
      #   Array[WorkspaceAnalyzer::lsp_diagnostic]
      def expectations(summary, resolution)
        messages = [] #: Array[String]
        if summary[:expected_sr].positive? && !summary[:expectation_met]
          messages << Messages.translate(
            "conflict.shift_reduce_expected", actual: summary[:sr], expected: summary[:expected_sr]
          )
        end
        if summary[:rr_expectation_met] == false
          messages << Messages.translate(
            "conflict.reduce_reduce_expected", actual: summary[:rr], expected: summary[:expected_rr]
          )
        end
        messages.map { |message| diagnostic(resolution, nil, message, "ibex.conflict", WARNING) }
      end

      # @rbs (Array[String] tokens) -> String
      def token_list(tokens)
        names = tokens.uniq
        listed = names.first(TOKENS_PER_CONFLICT).join(", ")
        names.length > TOKENS_PER_CONFLICT ? "#{listed}, ..." : listed
      end

      # @rbs (Frontend::Resolution resolution, IR::location? location, String message, String code, Integer severity) ->
      #   WorkspaceAnalyzer::lsp_diagnostic
      def diagnostic(resolution, location, message, code, severity)
        file = location&.fetch(:file, nil)
        path = file ? File.expand_path(file, resolution.root_directory) : resolution.root_path
        @analyzer.located_diagnostic(
          path, location&.fetch(:line) || 1, location&.fetch(:column) || 1, message, code: code, severity: severity
        )
      end
    end
  end
end
