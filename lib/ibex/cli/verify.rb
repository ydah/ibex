# frozen_string_literal: true
# rbs_inline: enabled

require "json"
require "optparse"
require_relative "../verify"
require_relative "../ir"
require_relative "equiv"

module Ibex
  # CLI entry point for bounded, independent Automaton IR verification.
  module CLIVerify
    include CLIEquiv

    # @rbs!
    #   type verify_options = Hash[Symbol, untyped]

    private

    # @rbs (Array[String] arguments) -> Integer
    def run_verify_command(arguments)
      settings = verify_options(arguments)
      if settings[:help]
        @stdout.puts(settings.fetch(:help))
        return 0
      end
      operands = settings.fetch(:paths)
      unless operands.length == 1
        raise Ibex::Error, "(verify):1:1: verify requires exactly one Automaton IR or grammar file"
      end

      automaton = load_verify_automaton(operands.fetch(0), settings)
      verify_supplied_grammar!(automaton, settings[:grammar]) if settings[:grammar]
      result = Verify::Verifier.new(
        automaton,
        strict: settings.fetch(:strict),
        max_states: settings.fetch(:max_states),
        max_items: settings.fetch(:max_items)
      ).verify
      write_verify_result(result, settings.fetch(:format))
      result.valid? ? 0 : 1
    rescue Verify::BudgetExceeded => e
      violations = [] #: Array[Verify::Violation]
      report = {
        ibex_report: "verify", schema_version: 1, result: "budget_exhausted",
        strict: settings&.fetch(:strict, false), bounds: e.bounds, violations: violations
      }
      text = "result=budget_exhausted\nverification incomplete: #{e.message}"
      @stdout.puts(settings&.fetch(:format) == "text" ? text : JSON.pretty_generate(report))
      2
    end

    # @rbs (Array[String] arguments) -> verify_options
    def verify_options(arguments)
      settings = {
        paths: [], strict: false, max_states: nil, max_items: nil, format: "json",
        algorithm: Configuration::Registry.fetch("parser.algorithm").default,
        mode: Configuration::Registry.fetch("grammar.mode").default, configuration_explicit: []
      } #: verify_options
      parser = CommandOptionParser.new do |options|
        options.banner = "Usage: ibex verify [options] AUTOMATON.json|GRAMMAR"
        add_verify_grammar_options(options, settings)
        options.on("--strict", "include completeness and table-bisimulation checks") { settings[:strict] = true }
        options.on("--grammar=GRAMMAR", "require an exact embedded Grammar IR match") do |value|
          settings[:grammar] = value
        end
        options.on("--max-states=N", Integer, "maximum independently derived states") do |value|
          settings[:max_states] = positive_verify_budget(value, "max-states")
        end
        options.on("--max-items=N", Integer, "maximum independently derived items") do |value|
          settings[:max_items] = positive_verify_budget(value, "max-items")
        end
        options.on("--format=FORMAT", %w[json text], "json or text") { |value| settings[:format] = value }
        options.on("--help", "show help") { settings[:help] = options.to_s }
      end
      settings[:paths] = parser.parse(arguments)
      settings[:algorithm] = local_configuration_value(settings, "parser.algorithm")
      settings
    end

    # @rbs (OptionParser options, verify_options settings) -> void
    def add_verify_grammar_options(options, settings)
      options.on(
        "--algorithm=NAME", Configuration::Registry::CLI_ALGORITHM_VALUES, "algorithm for a grammar input"
      ) do |value|
        set_local_configuration_option(settings, :algorithm, value.to_sym)
      end
      options.on("--mode=MODE", %w[default extended], "grammar mode") do |value|
        set_local_configuration_option(settings, :mode, value.to_sym)
        set_configuration_option(:mode, value.to_sym)
      end
    end

    # A grammar is built in memory, because the Automaton IR of a large canonical table takes gigabytes.
    # @rbs (String path, verify_options settings) -> IR::Automaton
    def load_verify_automaton(path, settings)
      explicit = algorithm_explicit_equiv?(settings)
      source = File.binread(path)
      unless source.lstrip.start_with?("{")
        return build_equiv_automaton(normalize_grammar_path(path), settings.fetch(:algorithm), explicit)
      end
      raise Ibex::Error, "(cli):1:1: --algorithm cannot be combined with Automaton IR analysis input" if explicit

      value = IR::Validator.validate(source)
      return value if value.is_a?(IR::Automaton)

      raise Ibex::Error, "#{path}:1:1: verify requires Automaton IR"
    end

    # @rbs (IR::Automaton automaton, String path) -> void
    def verify_supplied_grammar!(automaton, path)
      value = IR::Validator.validate(File.binread(path))
      raise Ibex::Error, "#{path}:1:1: --grammar requires Grammar IR" unless value.is_a?(IR::Grammar)
      return if IR::Serialize.dump(value) == IR::Serialize.dump(automaton.grammar)

      raise Ibex::Error, "#{path}:1:1: Grammar IR does not match the automaton's embedded grammar"
    end

    # @rbs (Verify::Result result, String format) -> void
    def write_verify_result(result, format)
      if format == "json"
        @stdout.puts(JSON.pretty_generate(result.to_h))
        return
      end

      @stdout.puts("result=#{result.valid? ? 'valid' : 'invalid'} algorithm=#{result.algorithm}")
      result.violations.each do |violation|
        @stdout.puts("#{violation.id} #{violation.location}: #{violation.message}")
      end
    end

    # @rbs (Integer value, String name) -> Integer
    def positive_verify_budget(value, name)
      return value if value.positive?

      raise InvalidOptionValue, "--#{name} must be positive"
    end
  end
end
