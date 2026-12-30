# frozen_string_literal: true

require "json"
require "optparse"
require_relative "../frontend"

module Ibex
  # Batch frontend diagnostics subcommand.
  module CLIDiagnostics
    DIAGNOSTICS_SCHEMA_VERSION = 1 #: Integer
    DEFAULT_MAX_DIAGNOSTICS = 20 #: Integer

    # @rbs!
    #   type diagnostic_settings = Hash[Symbol, untyped]
    #
    #   private def input_path: (Array[String]) -> String
    #   private def name_operands: (String, Array[String]) -> String
    #   private def local_configuration_value: (Hash[Symbol, Object?], String) -> Object?
    #   private def set_local_configuration_option: (Hash[Symbol, Object?], Symbol, Object?) -> void

    private

    # @rbs (Array[String] arguments) -> Integer
    def run_diagnose_command(arguments)
      settings = {
        format: "text", max_diagnostics: DEFAULT_MAX_DIAGNOSTICS,
        mode: Configuration::Registry.fetch("grammar.mode").default, configuration_explicit: []
      } #: diagnostic_settings
      parser = diagnostics_option_parser(settings)
      remaining = parser.parse(arguments)
      settings[:mode] = local_configuration_value(settings, "grammar.mode")
      if settings[:help]
        @stdout.puts(parser)
        return 0
      end

      path = input_path(remaining)
      result = Frontend::Parser.new(File.binread(path), file: path, mode: settings.fetch(:mode))
                               .parse_with_diagnostics(max_diagnostics: settings.fetch(:max_diagnostics))
      result = resolve_diagnostic_result(result, path, settings) if result.success?
      write_diagnostics(result, format: settings.fetch(:format))
      result.success? ? 0 : 1
    end

    # Cross-file recovery is deliberately bounded to the first resolver error.
    # @rbs (Frontend::ParseResult result, String path, diagnostic_settings settings) -> Frontend::ParseResult
    def resolve_diagnostic_result(result, path, settings)
      resolution = Frontend::Resolver.new(path, mode: settings.fetch(:mode)).resolve
      grammar_diagnostic_result(result, resolution, path, settings)
    rescue Frontend::ResolutionIOError
      raise
    rescue Ibex::Error => e
      diagnostic = located_diagnostic(e.message, path, code: "frontend.resolution_error")
      Frontend::ParseResult.new(diagnostics: [diagnostic], ast: nil, document: nil)
    end

    # @rbs (Frontend::ParseResult result, Frontend::Resolution resolution, String path,
    #   diagnostic_settings settings) -> Frontend::ParseResult
    def grammar_diagnostic_result(result, resolution, path, settings)
      Normalizer.new(resolution, mode: settings.fetch(:mode)).normalize
      result
    rescue Ibex::Error => e
      diagnostics = e.messages.first(settings.fetch(:max_diagnostics)).map do |message|
        located_diagnostic(message, path, code: "grammar.error")
      end
      Frontend::ParseResult.new(diagnostics: diagnostics, ast: result.ast, document: result.document)
    end

    # @rbs (String rendered, String fallback_file, code: String) -> Frontend::Diagnostic
    def located_diagnostic(rendered, fallback_file, code:)
      rendered = name_operands(rendered, [fallback_file])
      match = rendered.match(/\A(.+?):(\d+):(\d+): (.*)\z/m)
      location = if match
                   Frontend::Location.new(
                     file: match[1].to_s, line: Integer(match[2].to_s), column: Integer(match[3].to_s)
                   )
                 else
                   Frontend::Location.new(file: fallback_file, line: 1, column: 1)
                 end
      message = match ? match[4].to_s : rendered
      Frontend::Diagnostic.new(
        code: code, phase: :syntax, message: message, location: location, rendered: rendered
      )
    end

    # @rbs (diagnostic_settings settings) -> OptionParser
    def diagnostics_option_parser(settings)
      CommandOptionParser.new do |options|
        options.banner = "Usage: ibex diagnose [options] grammarfile"
        options.on("--format=FORMAT", %w[text json], "text or json") { |value| settings[:format] = value }
        options.on("--max-diagnostics=N", "positive diagnostic limit") do |value|
          settings[:max_diagnostics] = positive_diagnostic_limit(value)
        end
        options.on("--mode=MODE", %w[default extended], "grammar mode") do |value|
          set_local_configuration_option(settings, :mode, value.to_sym)
        end
        options.on("--help", "show help") { settings[:help] = true }
      end
    end

    # @rbs (String value) -> Integer
    def positive_diagnostic_limit(value)
      limit = Integer(value, 10)
      return limit if limit.positive?

      raise InvalidOptionValue, "max diagnostics must be positive"
    rescue ArgumentError
      raise InvalidOptionValue, "max diagnostics must be a positive integer"
    end

    # @rbs (Frontend::ParseResult result, format: String) -> void
    def write_diagnostics(result, format:)
      if format == "json"
        @stdout.puts(JSON.pretty_generate(diagnostics_document(result)))
      else
        result.diagnostics.each { |diagnostic| @stdout.puts(localized_diagnostic_text(diagnostic)) }
      end
    end

    # @rbs (Frontend::ParseResult result) -> Hash[String, Object?]
    def diagnostics_document(result)
      {
        "ibex_diagnostics" => "frontend",
        "schema_version" => DIAGNOSTICS_SCHEMA_VERSION,
        "success" => result.success?,
        "ast_available" => !result.ast.nil?,
        "diagnostics" => result.diagnostics.map { |diagnostic| localized_diagnostic_hash(diagnostic) }
      }
    end

    # @rbs (Frontend::Diagnostic diagnostic) -> String
    def localized_diagnostic_text(diagnostic)
      return diagnostic.to_s if @language == "en"

      "#{diagnostic.location}: #{localized_diagnostic_message(diagnostic)}"
    end

    # @rbs (Frontend::Diagnostic diagnostic) -> Hash[Symbol, Object?]
    def localized_diagnostic_hash(diagnostic)
      diagnostic.to_h.merge(message: localized_diagnostic_message(diagnostic))
    end

    # @rbs (Frontend::Diagnostic diagnostic) -> String
    def localized_diagnostic_message(diagnostic)
      id = "diagnostic.#{diagnostic.code}"
      id = "diagnostic.generic" unless Messages.known?(id)
      Messages.translate(id, language: @language, detail: diagnostic.message)
    end
  end
end
