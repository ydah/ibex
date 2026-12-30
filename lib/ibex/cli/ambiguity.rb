# frozen_string_literal: true

require "json"
require "optparse"
require_relative "../codegen/ambiguity"

module Ibex
  # Bounded grammar ambiguity checking for CI and human inspection.
  module CLIAmbiguity
    # @rbs!
    #   private def print_help: (OptionParser) -> Integer
    #   private def input_path: (Array[String]) -> String
    #   private def positive_counterexample_limit: (Integer, String) -> Integer
    #   private def normalize_grammar_path: (String) -> IR::Grammar
    #   private def configuration_value: (String) -> untyped
    #   private def set_configuration_option: (Symbol, Object?) -> void

    private

    # @rbs (Array[String] arguments) -> Integer
    def run_check_command(arguments)
      parser = ambiguity_option_parser
      remaining = parser.parse(arguments)
      return print_help(parser) if @options[:help]
      raise Ibex::Error, "(cli):1:1: check command requires --ambiguity" unless @options[:check_ambiguity]

      grammar = activate_analysis_grammar(normalize_grammar_path(input_path(remaining)))
      automaton = LALR::Builder.new(
        grammar, algorithm: configuration_value("parser.algorithm"),
                 entry_isolation: configuration_value("parser.entries") == :isolated
      ).build
      check = Codegen::Ambiguity.new(
        automaton,
        unresolved: @options[:check_unresolved] == true,
        max_tokens: @options.fetch(:counterexample_max_tokens),
        max_configurations: @options.fetch(:counterexample_max_configurations)
      )
      output = @options[:check_format] == "json" ? JSON.pretty_generate(check.to_h) : check.render_text
      @stdout.puts(output)
      check.exit_status
    end

    # @rbs () -> OptionParser
    def ambiguity_option_parser
      CommandOptionParser.new do |options| # rubocop:disable Metrics/BlockLength
        options.banner = "Usage: ibex check --ambiguity [options] grammarfile"
        options.on("--ambiguity", "search parser conflicts for ambiguous sentences") do
          @options[:check_ambiguity] = true
        end
        options.on("--unresolved", "check only conflicts that no precedence resolves") do
          @options[:check_unresolved] = true
        end
        options.on("--max-tokens=N", Integer, "maximum sentence length (default: 32)") do |value|
          @options[:counterexample_max_tokens] = positive_counterexample_limit(value, "--max-tokens")
        end
        options.on("--max-configurations=N", Integer, "maximum configurations per conflict (default: 50000)") do |value|
          @options[:counterexample_max_configurations] = positive_counterexample_limit(value, "--max-configurations")
        end
        options.on("--format=FORMAT", %w[text json], "text or json (default: text)") do |value|
          @options[:check_format] = value
        end
        options.on(
          "--algorithm=NAME", Configuration::Registry::CLI_ALGORITHM_VALUES, "parser construction algorithm"
        ) do |value|
          set_configuration_option(:algorithm, value.to_sym)
        end
        options.on("--entry-isolation", "build independent state sets for each start symbol") do
          set_configuration_option(:entry_isolation, true)
        end
        options.on("--mode=MODE", %w[default extended], "grammar mode") do |value|
          set_configuration_option(:mode, value.to_sym)
        end
        options.on("--help", "show help") { @options[:help] = true }
      end
    end

    # @rbs!
    #   private def activate_analysis_grammar: (IR::Grammar, ?options: Hash[Symbol, Object?],
    #     ?explicit_keys: Array[Symbol]) -> IR::Grammar
  end
end
