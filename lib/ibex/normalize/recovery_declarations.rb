# frozen_string_literal: true

module Ibex
  # Recovery declaration extraction and post-interning symbol validation.
  module NormalizeRecoveryDeclarations
    private

    # @rbs () -> void
    def reject_duplicate_expectations
      # @type self: Normalizer
      [Frontend::AST::Expect, Frontend::AST::ExpectRR].each do |kind|
        second = @ast.declarations.grep(kind)[1]
        next unless second

        fail_at(second.loc, "duplicate #{Frontend::AST::ROOT_ONLY_DECLARATION_NAMES.fetch(kind)} declaration")
      end
    end

    # @rbs (Frontend::AST::Start | Frontend::AST::Recovery | Frontend::AST::OnErrorReduce |
    #   Frontend::AST::GrammarTest declaration) -> void
    def read_parser_control_declaration(declaration)
      # @type self: Normalizer
      case declaration
      when Frontend::AST::Start then read_start_declaration(declaration)
      when Frontend::AST::Recovery then read_recovery_declaration(declaration)
      when Frontend::AST::OnErrorReduce then read_on_error_reduce_declaration(declaration)
      when Frontend::AST::GrammarTest then read_grammar_test(declaration)
      end
    end

    # @rbs (Frontend::AST::GrammarTest declaration) -> void
    def read_grammar_test(declaration)
      # @type self: Normalizer
      fail_at(declaration.loc, "%test requires extended mode") unless @mode == :extended
      unless %i[accept reject].include?(declaration.expectation)
        fail_at(declaration.loc, "unknown %test expectation #{declaration.expectation.inspect}")
      end
      if @grammar_tests.any? do |test|
           test[:expectation] == declaration.expectation && test[:source] == declaration.source
         end
        fail_at(declaration.loc, "duplicate %test #{declaration.expectation} source")
      end

      @grammar_tests << {
        expectation: declaration.expectation,
        source: declaration.source,
        loc: source_location(declaration.loc)
      }
    end

    # @rbs (Frontend::AST::Recovery declaration) -> void
    def read_recovery_declaration(declaration)
      # @type self: Normalizer
      fail_at(declaration.loc, "duplicate %recover declaration") if @recovery_sync_location
      fail_at(declaration.loc, "%recover sync requires at least one token") if declaration.sync_tokens.empty?
      unless declaration.sync_tokens.uniq.length == declaration.sync_tokens.length
        fail_at(declaration.loc, "%recover sync tokens must be unique")
      end

      @recovery_sync_tokens = declaration.sync_tokens
      @recovery_sync_location = declaration.loc
    end

    # @rbs (Frontend::AST::OnErrorReduce declaration) -> void
    def read_on_error_reduce_declaration(declaration)
      # @type self: Normalizer
      fail_at(declaration.loc, "%on_error_reduce requires at least one nonterminal") if declaration.names.empty?
      declaration.names.each do |name|
        fail_at(declaration.loc, "duplicate %on_error_reduce symbol #{name}") if
          @on_error_reduce_locations.key?(name)

        @on_error_reduce_locations[name] = declaration.loc
      end
      @on_error_reduce_groups << declaration.names
    end

    # @rbs () -> void
    def validate_recovery_declarations
      # @type self: Normalizer
      validate_recovery_sync_tokens
      @on_error_reduce_groups.flatten.each do |name|
        definition = @symbols_by_name[name]
        next if definition&.nonterminal?

        location = @on_error_reduce_locations.fetch(name)
        hint = suggestion(name) unless definition
        fail_at(location, "%on_error_reduce references terminal or missing nonterminal #{name}#{hint}")
      end
    end

    # @rbs () -> void
    def validate_recovery_sync_tokens
      # @type self: Normalizer
      @recovery_sync_tokens.each do |name|
        next if name != "error" && @symbols_by_name[name]&.terminal?

        fail_at(@recovery_sync_location || @ast.loc,
                "%recover sync references nonterminal or missing token #{name}#{symbol_suggestion(name, :terminal)}")
      end
    end

    # @rbs (String name, ?Symbol? kind) -> String
    def symbol_suggestion(name, kind = nil)
      # @type self: Normalizer
      return "" if @symbols_by_name.key?(name)

      symbols = @symbols_by_name.values.select { |symbol| kind.nil? || symbol.kind == kind }
      suggestion(name, symbols.map(&:name).grep(/\A[A-Za-z_]\w*\z/) - ["error"])
    end
  end
end
