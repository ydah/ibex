# frozen_string_literal: true

module Ibex
  # Checks the names of `%param` declarations.
  module NormalizeParserParameters
    # Instance variables of the generated parser. A `%param` with such a name would lose its value.
    PARSER_STATE_NAMES = %w[
      accept_requested driver_status green_builder green_cache green_cache_override green_initial_state green_kinds
      green_memo_stack green_parse_memo_valid green_pending_skipped green_reused_right_edge green_token_states
      incremental_reused_descendants location_stack lookahead lookahead_location lookahead_value parse_session_state
      push_status racc_vstack recovery_attempts recovery_location recovery_shifts repair_input_buffer repair_policy
      repair_search_results repair_selected resource_limits runtime_driver_thread runtime_event_sequence
      runtime_fast_path runtime_fast_path_hooks_mutated runtime_fast_path_singleton_ancestors
      runtime_fast_path_tracker_installed runtime_lookahead_token_display runtime_observation_mutex runtime_observers
      runtime_parser_tables runtime_source runtime_step_observers semantic_error semantic_location_names
      semantic_locations semantic_result_location state_stack sync_recovery_context sync_recovery_observers
      sync_recovery_token_data syntax_diagnostics syntax_only syntax_parse_memo syntax_root trace_value_printer
      unknown_token_id unknown_token_name value_stack vstack yydebug yydebug_output
    ].freeze #: Array[String]
    LEXER_STATE_NAMES = %w[
      lexer_byte_column lexer_byte_offset lexer_candidates lexer_column lexer_cst_trivia_kinds lexer_cst_trivia_policy
      lexer_emission lexer_file lexer_first_bytes lexer_has_token lexer_input lexer_lexeme lexer_line
      lexer_pending_green_trivia lexer_skip_requested lexer_states
    ].freeze #: Array[String]

    private

    # @rbs (Frontend::AST::Parameter declaration) -> void
    def read_parser_parameter(declaration)
      # @type self: Normalizer
      if @parser_parameters.any? { |parameter| parameter[:name] == declaration.name }
        fail_at(declaration.loc, "duplicate %param declaration for #{declaration.name}")
      end
      unless declaration.name.match?(/\A[a-z_][a-zA-Z0-9_]*\z/)
        fail_at(declaration.loc, "%param name #{declaration.name.inspect} must be a Ruby local identifier")
      end
      if Normalizer::RUBY_KEYWORDS.include?(declaration.name)
        fail_at(declaration.loc, "%param name #{declaration.name.inspect} is a Ruby keyword")
      end
      if reserved_parameter_name?(declaration.name)
        fail_at(declaration.loc, "%param name #{declaration.name.inspect} is used by the generated parser")
      end

      @parser_parameters << { name: declaration.name, semantic_type: declaration.semantic_type }
    end

    # @rbs (String name) -> bool
    def reserved_parameter_name?(name)
      # @type self: Normalizer
      name.start_with?("_ibex_") || Normalizer::RESERVED_NAMES.include?(name) || PARSER_STATE_NAMES.include?(name) ||
        (LEXER_STATE_NAMES.include?(name) && @ast.declarations.any?(Frontend::AST::Lexer))
    end
  end
end
