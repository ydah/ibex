# frozen_string_literal: true

module Ibex
  # Builds the single current Grammar IR format for every normalized source.
  module NormalizeGrammarBuilder
    private

    # Paths in the IR are relative to the root grammar, so output does not depend on where the grammar is.
    # @rbs (Frontend::Location location) -> IR::location
    def source_location(location)
      { file: source_file(location.file), line: location.line, column: location.column }
    end

    # @rbs (String path) -> String
    def source_file(path)
      # @type self: Normalizer
      @resolution&.relative_path(path) || path
    end

    # @rbs () -> String?
    def source_root
      # @type self: Normalizer
      @resolution && "."
    end

    # @rbs (IR::location? location, String message) -> bot
    def fail_hash(location, message)
      # @type self: Normalizer
      root = @resolution&.root_directory
      file = root ? File.expand_path(location[:file], root) : location[:file] if location
      rendered = location ? "#{file}:#{location[:line]}:#{location[:column]}" : "(grammar):1:1"
      raise Ibex::Error, "#{rendered}: #{message}"
    end

    # An inline rule is not in the expanded grammar, so it cannot give a priority.
    # @rbs (String name) -> IR::GrammarSymbol?
    def precedence_symbol(name)
      # @type self: Normalizer
      definition = symbol(name)
      definition unless definition && @inline_symbol_ids.include?(definition.id)
    end

    # A rule can take the priority of a terminal that first appears in a later rule.
    # @rbs () -> void
    def resolve_late_precedences
      # @type self: Normalizer
      late = @late_precedences #: Hash[Integer, [String, IR::location]]
      late.each do |id, (name, location)|
        collect_errors do
          precedence = precedence_symbol(name)
          hint = suggestion(name, @precedence.keys)
          fail_hash(location, "undefined precedence symbol #{name}#{hint}") unless precedence
          @productions[id] = copy_production(@productions.fetch(id), id, precedence_override: precedence.id)
        end
      end
      raise_collected_errors
    end

    # @rbs (IR::ParserContract? parser_contract) -> IR::Grammar
    def build_grammar(parser_contract)
      # @type self: Normalizer
      keywords = {
        class_name: @ast.class_name, superclass: @ast.superclass, start: @start_name,
        expect: @expected_conflicts, options: @options, symbols: @symbols,
        mode: @mode, starts: @start_names, expect_rr: @expected_rr_conflicts,
        parser_parameters: @parser_parameters, value_printers: @value_printers.values,
        grammar_tests: @grammar_tests, lexer: normalize_lexer,
        recovery: { sync_tokens: @recovery_sync_tokens, on_error_reduce: @on_error_reduce_groups },
        productions: @productions, user_code: normalized_user_code,
        conversions: @conversions, warnings: @warnings.uniq, user_code_chunks: normalized_user_code_chunks,
        source_provenance: { file: source_file(@ast.loc.file), root: source_root, byte_span: nil }
      } #: { class_name: String, superclass: String?, start: String, expect: Integer, options: IR::grammar_options, symbols: Array[IR::GrammarSymbol], productions: Array[IR::Production], user_code: Hash[String, String], conversions: Hash[String, String], warnings: Array[IR::grammar_warning] } # rubocop:disable Layout/LineLength -- inline Steep shape mirrors the normalized builder contract.

      IR::Grammar.new(**keywords, parser_contract: parser_contract || IR::ParserContract.new) # steep:ignore Ruby::InsufficientKeywordArguments
    end
  end
end
