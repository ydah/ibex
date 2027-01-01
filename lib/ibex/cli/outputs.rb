# frozen_string_literal: true

module Ibex
  # Files, warnings, and progress emitted by CLI pipeline stages.
  # rubocop:disable Metrics/ModuleLength -- every pipeline output shares one reporting surface.
  module CLIOutputs
    # @rbs!
    #   private def register_artifact: (Symbol, String, String, ?mode: Integer?, ?status: bool) -> Artifact
    #   private def configuration_value: (String) -> Object?

    # Ruby adds the name of its own C function to the message of a system error.
    RUBY_FUNCTION = / @ (?:rb_|dir_|apply2)\w+(?= - )/ #: Regexp
    WARNING_MESSAGE_IDS = {
      undeclared_terminal: "warning.undeclared_terminal",
      unused_terminal: "warning.unused_terminal",
      unused_precedence: "warning.unused_precedence",
      unreachable_terminal: "warning.unreachable_terminal",
      unreachable_nonterminal: "warning.unreachable_nonterminal",
      duplicate_production: "warning.duplicate_production",
      duplicate_precedence: "warning.duplicate_precedence",
      implicit_empty: "warning.implicit_empty",
      invalid_action: "warning.invalid_action",
      invalid_user_code: "warning.invalid_user_code",
      unused_conversion: "warning.unused_conversion",
      undeclared_emission: "warning.undeclared_emission",
      unemitted_terminal: "warning.unemitted_terminal",
      unknown_lexer_state: "warning.unknown_lexer_state",
      unselected_lexer_rule: "warning.unselected_lexer_rule",
      silent_lexer_rule: "warning.silent_lexer_rule",
      missing_value: "warning.missing_value",
      bison_value: "warning.bison_value",
      empty_language: "warning.empty_language",
      unreduced_production: "warning.unreduced_production",
      lexer_redos: "warning.lexer_redos"
    }.freeze #: Hash[Symbol, String]

    private

    # @rbs (String value) -> Array[Symbol]
    def warning_categories(value)
      categories = value.split(",").map(&:strip).reject(&:empty?).map(&:to_sym)
      unknown = categories - %i[all error none]
      raise InvalidOptionValue, "unknown warning category #{unknown.first}" if unknown.any?
      raise InvalidOptionValue, "a warning category is required" if categories.empty?
      if categories.include?(:none) && categories.length > 1
        raise InvalidOptionValue, "warning category none cannot be combined"
      end

      categories
    end

    # @rbs (IR::Grammar grammar, String input_path) -> void
    def handle_grammar_warnings(grammar, input_path)
      categories = @options[:warnings]
      return if categories.nil? || categories.include?(:none)

      require_relative "../codegen/action_syntax"
      warnings = grammar.warnings + Codegen::ActionSyntax.warnings(grammar)
      return if warnings.empty?

      if categories.include?(:error)
        promoted = warnings.map do |warning|
          format_grammar_warning(warning, input_path, promoted: true)
        end
        raise Ibex::Error, promoted.join("\n")
      end

      warnings.each { |warning| @stderr.puts(format_grammar_warning(warning, input_path)) }
    end

    # @rbs (IR::grammar_warning warning, String input_path, ?promoted: bool) -> String
    def format_grammar_warning(warning, input_path, promoted: false)
      location = warning[:loc]
      rendered = if location
                   "#{input_location_file(location, input_path)}:#{location[:line] || 1}:#{location[:column] || 1}"
                 else
                   "#{input_path}:1:1"
                 end
      label_id = promoted ? "label.warning_as_error" : "label.warning"
      label = Messages.translate(label_id, language: @language)
      "#{rendered}: #{label}: #{grammar_warning_message(warning)}"
    end

    # Files in the IR are relative to the root grammar.
    # @rbs (IR::location location, String input_path) -> String
    def input_location_file(location, input_path)
      file = location[:file]
      return input_path if file.nil? || file == File.basename(input_path)

      File.expand_path(file) == file ? file : File.join(File.dirname(input_path), file).delete_prefix("./")
    end

    # @rbs [T] (Frontend::Resolution resolution, String input_path) { () -> T } -> T
    def with_input_locations(resolution, input_path)
      yield
    rescue Ibex::Error => e
      file = e.message[/\A([^:\n]+):\d+:\d+: /, 1]
      raise unless file && resolution.files.include?(File.join(resolution.root_directory, file))

      raise e.class, input_location_file({ file: file, line: 1, column: 1 }, input_path) +
                     e.message.delete_prefix(file)
    end

    # @rbs (IR::grammar_warning warning) -> String
    def grammar_warning_message(warning)
      id = WARNING_MESSAGE_IDS.fetch(warning[:type]) { |type| return type.to_s }
      id = "warning.lexer_redos_symbol" if warning[:type] == :lexer_redos && warning[:symbol]
      values = warning.to_h.transform_values(&:to_s) #: Hash[Symbol, String]
      Messages.translate(id, language: @language, **values)
    end

    # @rbs (IR::Automaton automaton, String input_path) -> void
    def report_conflicts(automaton, input_path)
      messages = conflict_messages(automaton.conflict_summary, input_path)
      note = explanation_note(automaton.conflict_summary, input_path) if messages.any?
      messages += loop_messages(automaton, input_path)
      if @options[:warnings]&.include?(:error) && messages.any?
        promoted = messages.map do |message|
          Messages.translate("conflict.treated_as_error", language: @language, detail: message)
        end
        raise Ibex::Error, [*promoted, note].compact.join("\n")
      end
      raise Ibex::Error, [messages.fetch(0), note].compact.join("\n") if fatal_expect_mismatch?(automaton)

      [*messages, note].compact.each { |message| @stderr.puts(message) }
      report_unreduced_productions(automaton, input_path)
    end

    # Never an error, because `expect` can declare the conflict that causes it.
    # @rbs (IR::Automaton automaton, String input_path) -> void
    def report_unreduced_productions(automaton, input_path)
      categories = @options[:warnings]
      return if categories.nil? || categories.include?(:none)

      require_relative "../lalr/unreduced_productions"
      LALR::UnreducedProductions.warnings(automaton).each do |warning|
        @stderr.puts(format_grammar_warning(warning, input_path))
      end
    end

    # @rbs (IR::conflict_summary summary, String input_path) -> String?
    def explanation_note(summary, input_path)
      return if @options[:from] || (summary[:sr] + summary[:rr]).zero?

      options = %i[algorithm mode].filter_map do |name|
        "--#{name}=#{@options[name]} " if @configuration_explicit_options[name]
      end
      command = "ibex explain --unresolved #{options.join}#{input_path}"
      "#{input_path}:1:1: #{Messages.translate('note.explain', language: @language, command: command)}"
    end

    # racc ignores the directive when the grammar has no shift/reduce conflict.
    # @rbs (IR::Automaton automaton) -> bool
    def fatal_expect_mismatch?(automaton)
      summary = automaton.conflict_summary
      automaton.grammar.options.fetch(:error_on_expect_mismatch, false) &&
        !summary[:expectation_met] && summary[:sr].positive?
    end

    # @rbs (IR::Automaton automaton, String input_path) -> Array[String]
    def loop_messages(automaton, input_path)
      require_relative "../lalr/reduction_loop"
      found = LALR::ReductionLoop.new(automaton).call
      return [] unless found

      location = found[:production].origin[:loc] #: IR::location?
      position = "#{input_path}:1:1"
      position = "#{input_location_file(location, input_path)}:#{location[:line]}:#{location[:column]}" if location
      symbol = automaton.grammar.symbol_by_id(found[:production].lhs)&.name
      detail = Messages.translate(
        "conflict.endless_reduction", language: @language, symbol: symbol, sentence: found[:tokens].join(" ")
      )
      ["#{position}: #{detail}"]
    end

    # @rbs (IR::conflict_summary summary, String input_path) -> Array[String]
    def conflict_messages(summary, input_path)
      messages = [] #: Array[String]
      unless summary[:expectation_met]
        detail = Messages.translate(
          "conflict.shift_reduce_expected",
          language: @language,
          actual: summary[:sr],
          expected: summary[:expected_sr]
        )
        messages << "#{input_path}:1:1: #{detail}"
      end
      if summary.key?(:rr_expectation_met)
        unless summary[:rr_expectation_met]
          detail = Messages.translate(
            "conflict.reduce_reduce_expected",
            language: @language,
            actual: summary[:rr],
            expected: summary[:expected_rr]
          )
          messages << "#{input_path}:1:1: #{detail}"
        end
      elsif summary[:rr].positive?
        detail = Messages.translate("conflict.reduce_reduce", language: @language, actual: summary[:rr])
        messages << "#{input_path}:1:1: #{detail}"
      end
      messages
    end

    # @rbs (IR::Automaton automaton, String input_path) -> void
    # rubocop:disable Metrics/AbcSize -- the bounded comparison reports each conflict class independently.
    def suggest_ielr(automaton, input_path)
      return unless @options[:suggest_ielr]
      return unless automaton.algorithm == "lalr1"
      return unless configuration_value("parser.algorithm") == :lalr

      summary = automaton.conflict_summary
      return if summary[:expectation_met] && summary.fetch(:rr_expectation_met, summary[:rr].zero?)

      ielr = LALR::Builder.new(
        Configuration::AnalysisGrammar.for_algorithm(automaton.grammar, :ielr),
        algorithm: :ielr, ielr_strategy: :direct, entry_isolation: configuration_value("parser.entries") == :isolated
      ).build
      removed_sr = [summary[:sr] - ielr.conflict_summary[:sr], 0].max
      removed_rr = [summary[:rr] - ielr.conflict_summary[:rr], 0].max
      avoided = [] #: Array[String]
      avoided << conflict_count(removed_sr, "shift/reduce") if removed_sr.positive?
      avoided << conflict_count(removed_rr, "reduce/reduce") if removed_rr.positive?
      return if avoided.empty?

      conjunction = @language == "ja" ? "、" : " and "
      detail = Messages.translate("note.ielr", language: @language, avoided: avoided.join(conjunction))
      @stderr.puts("#{input_path}:1:1: #{detail}")
    end
    # rubocop:enable Metrics/AbcSize

    # @rbs (Integer count, String kind) -> String
    def conflict_count(count, kind)
      plural = @language == "en" && count != 1 ? "s" : ""
      Messages.translate("conflict.count", language: @language, count: count, kind: kind, plural: plural)
    end

    # @rbs (IR::Automaton automaton, String input_path) -> void
    def write_report(automaton, input_path)
      require_relative "../codegen/report"
      path = @options[:log_file] || default_output_path(input_path, ".output")
      report = Codegen::Report.render(
        automaton,
        max_tokens: @options[:counterexample_max_tokens],
        max_configurations: @options[:counterexample_max_configurations]
      )
      register_artifact(:report, path, report, status: true)
    end

    # @rbs (String input_path, String extension) -> String
    def default_output_path(input_path, extension)
      directory = File.dirname(input_path)
      basename = File.basename(input_path)
      replaced = basename.sub(/\.[^.]+\z/, extension)
      replaced = "#{basename}#{extension}" if replaced == basename
      directory == "." ? replaced : File.join(directory, replaced)
    end

    # @rbs (String message) -> void
    def report_status(message)
      @stderr.puts("ibex: #{message}") if @options[:status]
    end

    # @rbs (String path, String source) -> void
    def atomic_write_ir(path, source)
      require "tempfile"

      target_path = File.symlink?(path) ? File.realpath(path) : path
      directory = File.dirname(File.expand_path(target_path))
      basename = File.basename(target_path)
      Tempfile.create([".#{basename}.", ".tmp"], directory) do |temporary|
        temporary.binmode
        temporary.write(source)
        temporary.flush
        temporary.fsync
        temporary.chmod(ir_file_mode(target_path))
        temporary.close
        File.rename(temporary.path, target_path)
      end
    end

    # @rbs (String path) -> Integer
    def ir_file_mode(path)
      return File.stat(path).mode & 0o777 if File.exist?(path)

      0o666 & ~File.umask
    end
  end
  # rubocop:enable Metrics/ModuleLength
end
