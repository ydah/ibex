# frozen_string_literal: true

require "optparse"
require_relative "../coverage/missing_productions"
require_relative "../grammar_tests"

module Ibex
  # `%test` command parsing and human-readable result reporting.
  module CLIGrammarTests
    # @rbs!
    #   type grammar_test_settings = Hash[Symbol, untyped]
    #   private def print_help: (OptionParser) -> Integer
    #   private def resolve_grammar_path: (String) -> Frontend::Resolution
    #   private def with_input_locations: [T] (Frontend::Resolution, String) { () -> T } -> T
    #   private def input_location_file: (IR::location, String) -> String
    #   private def handle_grammar_warnings: (IR::Grammar, String) -> void
    #   private def build_automaton: (IR::Grammar, String) -> IR::Automaton
    #   private def configuration_value: (String) -> untyped
    #   private def mark_configuration_option: (Symbol) -> void

    private

    # @rbs (Array[String] arguments) -> Integer
    def run_grammar_tests_command(arguments)
      settings = default_grammar_test_settings
      options = grammar_test_option_parser(settings)
      remaining = options.parse(arguments)
      return print_help(options) if settings[:help]
      unless settings[:coverage].nil? || settings[:coverage].between?(1, 100)
        raise OptionParser::InvalidArgument, "coverage must be between 1 and 100"
      end

      path = single_grammar_test_path(remaining, options)
      @options[:mode] = settings[:mode]
      @options[:algorithm] = settings[:algorithm]
      @options[:entry_isolation] = settings[:entry_isolation]
      resolution = resolve_grammar_path(path)
      grammar = normalize_analysis_grammar(resolution)
      handle_grammar_warnings(grammar, path)
      automaton = build_automaton(grammar, path)
      runner = GrammarTests::Runner.new(automaton, timeout: settings[:timeout])
      results = with_input_locations(resolution, path) { runner.run }
      failures = render_grammar_test_results(results, path)
      coverage = settings[:coverage]
      return failures unless coverage

      render_grammar_test_coverage(automaton.grammar, runner.production_coverage(results), coverage, failures, path)
    end

    # @rbs () -> Hash[Symbol, untyped]
    def default_grammar_test_settings
      {
        mode: Configuration::Registry.fetch("grammar.mode").default,
        algorithm: Configuration::Registry.fetch("parser.algorithm").default,
        entry_isolation: Configuration::Registry.fetch("parser.entries").default == :isolated,
        timeout: GrammarTests::DEFAULT_TIMEOUT, coverage: nil
      }
    end

    # @rbs (Hash[Symbol, untyped] settings) -> OptionParser
    def grammar_test_option_parser(settings)
      CommandOptionParser.new do |options|
        options.banner = "Usage: ibex test [options] grammarfile"
        options.on("--mode=MODE", %w[default extended], "grammar mode") do |value|
          settings[:mode] = value.to_sym
          mark_configuration_option(:mode)
        end
        options.on(
          "--algorithm=NAME", Configuration::Registry::CLI_ALGORITHM_VALUES, "parser construction algorithm"
        ) do |value|
          settings[:algorithm] = value.to_sym
          mark_configuration_option(:algorithm)
        end
        options.on("--entry-isolation", "build independent state sets for each start symbol") do
          settings[:entry_isolation] = true
          mark_configuration_option(:entry_isolation)
        end
        options.on("--timeout=SECONDS", Integer, "whole-suite timeout (default: 10)") do |value|
          raise InvalidOptionValue, "--timeout must be positive" unless value.positive?

          settings[:timeout] = value
        end
        options.on("--coverage=PERCENT", Integer, "require production coverage (1..100)") do |value|
          settings[:coverage] = value
        end
        options.on("-h", "--help", "show this help") { settings[:help] = true }
      end
    end

    # @rbs (Array[String] remaining, OptionParser options) -> String
    def single_grammar_test_path(remaining, options)
      return remaining.fetch(0) if remaining.one?

      raise OptionParser::MissingArgument, options.banner if remaining.empty?

      raise OptionParser::InvalidArgument, "test accepts exactly one grammarfile"
    end

    # @rbs (Frontend::Resolution resolution) -> IR::Grammar
    def normalize_analysis_grammar(resolution)
      grammar = Normalizer.new(resolution, mode: configuration_value("grammar.mode")).normalize
      activate_analysis_grammar(grammar)
    end

    # @rbs!
    #   private def activate_analysis_grammar: (IR::Grammar, ?options: Hash[Symbol, Object?],
    #     ?explicit_keys: Array[Symbol]) -> IR::Grammar

    # @rbs (Array[GrammarTests::Result] results, String path) -> Integer
    def render_grammar_test_results(results, path)
      failures = 0
      results.each_with_index do |result, index|
        label = "#{result.expectation} #{input_location_file(result.location, path)}:#{result.location[:line]}"
        if result.passed?
          @stdout.puts("ok #{index + 1} - #{label}")
        else
          failures += 1
          @stdout.puts("not ok #{index + 1} - #{label} (#{grammar_test_failure(result)})")
          @stdout.puts(result.error_message.to_s.lines.map { |line| "# #{line}" }) if result.actual == :reject
        end
      end
      @stdout.puts("#{results.length} tests, #{failures} failures")
      failures.zero? ? 0 : 1
    end

    # @rbs (IR::Grammar grammar, GrammarTests::ProductionCoverage coverage, Integer minimum, Integer failures,
    #   String path) -> Integer
    def render_grammar_test_coverage(grammar, coverage, minimum, failures, path)
      @stdout.puts(
        format(
          "production coverage: %<covered>d/%<total>d (%<percentage>.1f%%), required %<minimum>d%%",
          covered: coverage.covered_ids.length, total: coverage.production_count,
          percentage: coverage.percentage, minimum: minimum
        )
      )
      unless coverage.complete?
        @stdout.puts("missing production ids: #{coverage.missing_ids.join(', ')}")
        @stdout.puts(
          Coverage::MissingProductions.lines(grammar, coverage.missing_ids) { |loc| input_location_file(loc, path) }
        )
      end
      failures.zero? && coverage.meets?(minimum) ? 0 : 1
    end

    # @rbs (GrammarTests::Result result) -> String
    def grammar_test_failure(result)
      return "parser #{result.actual}ed the input" unless result.actual == :error

      "#{result.error_class}: #{result.error_message}"
    end
  end
end
