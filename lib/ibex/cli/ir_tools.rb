# frozen_string_literal: true

require_relative "../ir"

module Ibex
  # CLI validation and structural comparison for current IR documents.
  module CLIIRTools
    # Reads an IR document, and names its file in an error.
    # @rbs (String path, ?String source) -> (IR::Grammar | IR::Automaton | IR::Lexer)
    def self.read_ir(path, source = File.binread(path))
      unless source.lstrip.start_with?("{")
        raise Ibex::Error, "#{path}:1:1: expected an IR document; `ibex --emit=grammar-ir` or " \
                           "`--emit=automaton-ir` writes one from a grammar"
      end

      IR::Validator.validate(source)
    rescue Ibex::Error => e
      raise e.class, e.message.sub(/\A\(ir\):/) { "#{path}:" }
    end

    private

    # @rbs (Array[String] arguments) -> Integer
    def run_compare_command(arguments)
      if arguments == ["--help"]
        @stdout.puts("Usage: ibex compare BEFORE_IR AFTER_IR")
        return 0
      end

      raise Ibex::Error, "(cli):1:1: compare requires exactly two IR files" unless arguments.length == 2

      before = CLIIRTools.read_ir(arguments.fetch(0))
      after = CLIIRTools.read_ir(arguments.fetch(1))
      compatible = (before.is_a?(IR::Grammar) && after.is_a?(IR::Grammar)) ||
                   (before.is_a?(IR::Automaton) && after.is_a?(IR::Automaton)) ||
                   (before.is_a?(IR::Lexer) && after.is_a?(IR::Lexer))
      raise Ibex::Error, "(cli):1:1: cannot compare different IR kinds" unless compatible

      @stdout.puts(JSON.pretty_generate(compare_ir(before, after)))
      0
    end

    # @rbs (IR::Grammar | IR::Automaton | IR::Lexer before,
    #   IR::Grammar | IR::Automaton | IR::Lexer after) -> Hash[Symbol, Object?]
    def compare_ir(before, after)
      return compare_grammars(before, after) if before.is_a?(IR::Grammar) && after.is_a?(IR::Grammar)
      if before.is_a?(IR::Automaton) && after.is_a?(IR::Automaton)
        return {
          kind: "automaton",
          algorithm: { before: before.algorithm, after: after.algorithm },
          states: numeric_change(before.states.length, after.states.length),
          transitions: numeric_change(transition_count(before), transition_count(after)),
          conflicts: %i[sr resolved_sr rr].to_h do |kind|
            [kind, numeric_change(summary_count(before, kind), summary_count(after, kind))]
          end,
          grammar: compare_grammars(before.grammar, after.grammar)
        }
      end
      return compare_lexers(before, after) if before.is_a?(IR::Lexer) && after.is_a?(IR::Lexer)

      raise Ibex::Error, "(cli):1:1: unsupported IR comparison"
    end

    # @rbs (IR::Lexer before, IR::Lexer after) -> Hash[Symbol, Object?]
    def compare_lexers(before, after)
      before_rules = before.rules.map { |rule| [rule.state, rule.kind, rule.token, rule.pattern, rule.options] }
      after_rules = after.rules.map { |rule| [rule.state, rule.kind, rule.token, rule.pattern, rule.options] }
      {
        kind: "lexer",
        states: { added: after.states - before.states, removed: before.states - after.states },
        rules: {
          added: after_rules - before_rules, removed: before_rules - after_rules,
          count: numeric_change(before.rules.length, after.rules.length)
        },
        warnings: numeric_change(before.warnings.length, after.warnings.length)
      }
    end

    # @rbs (IR::Grammar before, IR::Grammar after) -> Hash[Symbol, Object?]
    def compare_grammars(before, after)
      before_symbols = before.symbols.map(&:name)
      after_symbols = after.symbols.map(&:name)
      before_productions = production_shapes(before)
      after_productions = production_shapes(after)
      {
        kind: "grammar",
        symbols: { added: (after_symbols - before_symbols).sort, removed: (before_symbols - after_symbols).sort },
        productions: {
          added: (after_productions - before_productions).sort,
          removed: (before_productions - after_productions).sort,
          count: numeric_change(before.productions.length, after.productions.length)
        },
        warnings: numeric_change(before.warnings.length, after.warnings.length)
      }
    end

    # @rbs (IR::Grammar grammar) -> Array[String]
    def production_shapes(grammar)
      grammar.productions.map do |production|
        lhs = grammar.symbol_by_id(production.lhs)&.name || production.lhs.to_s
        rhs = production.rhs.map { |id| grammar.symbol_by_id(id)&.name || id.to_s }
        "#{lhs} -> #{rhs.join(' ')}"
      end
    end

    # @rbs (IR::Automaton automaton) -> Integer
    def transition_count(automaton)
      automaton.states.sum { |state| state.transitions.length }
    end

    # @rbs (IR::Automaton automaton, Symbol kind) -> Integer
    def summary_count(automaton, kind)
      value = automaton.conflict_summary.fetch(kind)
      return value if value.is_a?(Integer)

      raise Ibex::Error, "(ir):1:1: conflict count #{kind} must be an integer"
    end

    # @rbs (Integer before, Integer after) -> Hash[Symbol, Integer]
    def numeric_change(before, after)
      { before: before, after: after, delta: after - before }
    end
  end
end
