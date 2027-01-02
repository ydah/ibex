# frozen_string_literal: true
# rbs_inline: enabled

require_relative "location_span" unless defined?(Ibex::Runtime::LocationSpan)
require_relative "observation" unless defined?(Ibex::Runtime::Observation)
require_relative "resource_limits" unless defined?(Ibex::Runtime::ResourceLimits)
require_relative "parser_sync_recovery" unless defined?(Ibex::Runtime::ParserSyncRecovery)
require_relative "parse_session_state" unless defined?(Ibex::Runtime::ParseSessionState)
require_relative "table_format" unless defined?(Ibex::Runtime::PARSER_TABLE_FORMAT_VERSION)

module Ibex
  module Runtime
    # Steep models __dir__ as nilable although Ruby defines it for loaded files.
    # steep:ignore:start
    autoload :ASTData, File.join(__dir__, "ast_data")
    autoload :SyntaxSessionTrustError, File.join(__dir__, "syntax_session")
    autoload :SyntaxSessionCancelled, File.join(__dir__, "syntax_session")
    autoload :SyntaxSessionResourceLimitError, File.join(__dir__, "syntax_session")
    autoload :CancellationToken, File.join(__dir__, "syntax_session")
    autoload :SyntaxSessionLimits, File.join(__dir__, "syntax_session")
    autoload :SyntaxSessionMetrics, File.join(__dir__, "syntax_session")
    autoload :SyntaxSessionDiagnostic, File.join(__dir__, "syntax_session")
    autoload :SyntaxSessionResult, File.join(__dir__, "syntax_session")
    autoload :SyntaxSession, File.join(__dir__, "syntax_session")
    autoload :RepairPolicy, File.join(__dir__, "repair")
    autoload :RepairEdit, File.join(__dir__, "repair")
    autoload :RepairPlan, File.join(__dir__, "repair")
    autoload :RepairSearchResult, File.join(__dir__, "repair")
    autoload :RepairInput, File.join(__dir__, "repair")
    autoload :RepairAdvance, File.join(__dir__, "repair")
    autoload :RepairPriorityQueue, File.join(__dir__, "repair_priority_queue")
    autoload :RepairSearch, File.join(__dir__, "repair_search")
    autoload :SyntaxRepairEdit, File.join(__dir__, "syntax_repair")
    autoload :SyntaxRepairPlan, File.join(__dir__, "syntax_repair")
    autoload :SyntaxRepairResult, File.join(__dir__, "syntax_repair")
    autoload :SyntaxRepairer, File.join(__dir__, "syntax_repair")
    autoload :LexerInput, File.join(__dir__, "lexer_input")
    autoload :GeneratedLexer, File.join(__dir__, "generated_lexer")
    autoload :EventJSONLTracer, File.join(__dir__, "event_jsonl_tracer")
    # steep:ignore:end

    # Semantic values and lexer locations intentionally cross the runtime
    # boundary without a closed application type. Keep that boundary named so
    # the rest of the parser remains structurally typed.
    # @rbs!
    #   type runtime_value = untyped

    # Raised by the default parser error handler.
    class ParseError < StandardError
      attr_reader :token_id #: Integer?
      attr_reader :token_name #: String?
      attr_reader :token_value #: runtime_value
      attr_reader :expected_tokens #: Array[String]
      attr_reader :location #: runtime_value
      attr_reader :state #: Integer?
      attr_reader :suggestions #: Array[String]
      attr_reader :error_id #: String?

      # rubocop:disable Layout/LineLength
      # @rbs (?String? message, ?token_id: Integer?, ?token_name: String?, ?token_value: runtime_value, ?expected_tokens: Array[String], ?location: runtime_value, ?state: Integer?, ?suggestions: Array[String], ?error_id: String?, ?detail: String?) -> void
      # rubocop:enable Layout/LineLength
      def initialize(
        message = nil,
        token_id: nil,
        token_name: nil,
        token_value: nil,
        expected_tokens: [],
        location: nil,
        state: nil,
        suggestions: [],
        error_id: nil,
        detail: nil
      )
        @token_id = token_id
        @token_name = token_name
        @token_value = token_value
        @expected_tokens = expected_tokens.dup.freeze
        @location = location
        @state = state
        @suggestions = suggestions.dup.freeze
        @error_id = error_id&.dup&.freeze
        @detail = detail
        super(message || diagnostic_message)
      end

      # @rbs () -> String
      def location_label
        file = location_value(:file) || "(input)"
        line = location_value(:line) || 1
        column = location_value(:column) || 1
        "#{file}:#{line}:#{column}"
      end

      private

      # @rbs () -> String
      def diagnostic_message
        expected = @expected_tokens.empty? ? "" : "; expected #{@expected_tokens.join(', ')}"
        default = "unexpected #{@token_name || @token_id}#{unfinished_state}#{expected} (#{@token_value.inspect})"
        identifier = @error_id ? "[#{@error_id}] " : ""
        message = "#{location_label}: #{identifier}#{@detail || default}"
        source_line = location_value(:source_line).to_s
        width = [location_value(:column).to_i - 1, 0].max
        margin = source_line.each_char.take(width).map { |character| character == "\t" ? "\t" : " " }.join.ljust(width)
        message += "\n#{source_line}\n#{margin}^" unless source_line.empty?
        message += "\ndid you mean #{@suggestions.join(' or ')}?" unless @suggestions.empty?
        message
      end

      # A generated lexer is still inside a construct, such as a string, if the input ends in another state.
      # @rbs () -> String?
      def unfinished_state
        state = location_value(:ibex_lexer_start_state) if @token_id&.zero?
        " in lexer state #{state}" if state && state != :INITIAL
      end

      # @rbs (Symbol key) -> runtime_value
      def location_value(key)
        return nil unless @location
        return @location.public_send(key) if @location.respond_to?(key)
        return @location[key] || @location[key.to_s] if @location.is_a?(Hash)

        nil
      end
    end

    # Raised when a configured parser-session resource budget is exhausted.
    class ResourceLimitError < ParseError
      attr_reader :resource #: Symbol
      attr_reader :limit #: Integer
      attr_reader :observed #: Integer

      # @rbs (resource: Symbol, limit: Integer, observed: Integer, state: Integer?, location: runtime_value) -> void
      def initialize(resource:, limit:, observed:, state:, location:)
        @resource = resource
        @limit = limit
        @observed = observed
        super(
          "parser resource limit exceeded: #{resource} is #{observed}, configured maximum is #{limit}",
          state: state, location: location
        )
      end

      # @rbs () -> Hash[Symbol, runtime_value]
      def to_h
        {
          type: :resource_limit, resource: @resource, limit: @limit, observed: @observed,
          state: state, location: location
        }.freeze
      end
    end

    # rubocop:disable Metrics/ClassLength

    # Drives a table-defined LR parser without native extensions.
    #
    # Subclasses provide `.parser_tables`, returning `:tokens`, `:token_names`,
    # `:actions`, `:gotos`, and `:productions`, with optional
    # `:default_actions`, `:error_messages`, and `:recovery_sync_tokens`.
    # Actions are represented by
    # `[:shift, state]`, `[:reduce, production]`, `[:accept]`, or `[:error]`.
    # Format-v2 and newer generated production entries mark their five-argument
    # semantic methods with `location_action: true`. Format-v3 and newer
    # composed actions additionally use `composition_action: true` for the
    # six-argument contract carrying the lookahead location. Format-v4
    # location-free generated methods use `values_action: true` for a
    # one-argument values contract. Format-v5 additionally marks proven-safe
    # zero-to-four-value methods with `positional_action: true`. V1 and
    # unmarked application actions retain the historical two-argument
    # contract. Markers are honored only for the generated `_ibex_action_N`
    # Symbol shape, never for callables.
    class Parser
      # Keep direct singleton-hook mutation visible even when an application
      # replaces Ruby's mutation callbacks without calling super.
      module FastPathMutationTracker
        # @rbs (Ibex::Runtime::Parser parser, UnboundMethod lookup) -> bool
        def self.effective_for?(parser, lookup)
          added = lookup.bind_call(parser, :singleton_method_added) # @type var added: Method
          removed = lookup.bind_call(parser, :singleton_method_removed) # @type var removed: Method
          undefined = lookup.bind_call(parser, :singleton_method_undefined) # @type var undefined: Method
          added.owner.equal?(self) && removed.owner.equal?(self) && undefined.owner.equal?(self)
        rescue NameError
          false
        end

        # @rbs (*Module modules) -> self
        def extend(*modules)
          @runtime_fast_path = false
          @runtime_fast_path_hooks_mutated = true
          super
        end

        # The caller can prepend a hook to the returned class.
        # @rbs () -> Class
        def singleton_class
          @runtime_fast_path = false
          @runtime_fast_path_hooks_mutated = true
          super
        end

        private

        # @rbs (Symbol name) -> void
        def singleton_method_added(name)
          case name
          when :on_shift, :on_shift_location, :on_reduce, :on_reduce_location, :token_to_str
            @runtime_fast_path = false
            @runtime_fast_path_hooks_mutated = true
          end
          super
        end

        # @rbs (Symbol name) -> void
        def singleton_method_removed(name)
          case name
          when :on_shift, :on_shift_location, :on_reduce, :on_reduce_location, :token_to_str
            @runtime_fast_path = false
            @runtime_fast_path_hooks_mutated = true
          end
          super
        end

        # @rbs (Symbol name) -> void
        def singleton_method_undefined(name)
          case name
          when :on_shift, :on_shift_location, :on_reduce, :on_reduce_location, :token_to_str
            @runtime_fast_path = false
            @runtime_fast_path_hooks_mutated = true
          end
          super
        end
      end

      # Invalidates the generated-class hook cache when the parser class
      # changes its own effective hook surface.
      module FastPathClassMutationTracker
        # @rbs (Symbol name) -> void
        def method_added(name)
          __ibex_invalidate_fast_path_hooks(name)
          super
        end

        # @rbs (Symbol name) -> void
        def method_removed(name)
          __ibex_invalidate_fast_path_hooks(name)
          super
        end

        # @rbs (Symbol name) -> void
        def method_undefined(name)
          __ibex_invalidate_fast_path_hooks(name)
          super
        end

        # @rbs (*Module modules) -> self
        def include(*modules)
          __ibex_bump_fast_path_hook_version
          super
        end

        # @rbs (*Module modules) -> self
        def prepend(*modules)
          __ibex_bump_fast_path_hook_version
          super
        end

        private

        # @rbs (Symbol name) -> void
        def __ibex_invalidate_fast_path_hooks(name)
          __ibex_bump_fast_path_hook_version if FAST_PATH_HOOK_NAMES.include?(name)
        end

        # @rbs () -> void
        def __ibex_bump_fast_path_hook_version
          current = instance_variable_get(:@__ibex_fast_path_hook_version) || 0
          instance_variable_set(:@__ibex_fast_path_hook_version, current + 1)
          remove_instance_variable(:@__ibex_fast_path_hook_cache) if
            instance_variable_defined?(:@__ibex_fast_path_hook_cache)
        end

        private :method_added, :method_removed, :method_undefined
      end

      include Observation
      include ParserSyncRecovery

      ParseError = Ibex::Runtime::ParseError #: singleton(Ibex::Runtime::ParseError)
      EOF_TOKEN = 0 #: Integer
      ERROR_TOKEN = 1 #: Integer
      GENERATED_ACTION_NAME = /\A_ibex_action_\d+\z/ #: Regexp
      NO_LOOKAHEAD = Object.new.freeze #: Object
      RECOVERY_SHIFTS = 3 #: Integer
      FAST_PATH_HOOK_NAMES = %i[
        on_shift on_shift_location on_reduce on_reduce_location token_to_str
      ].freeze #: Array[Symbol]
      FAST_PATH_HOOK_REFERENCES = {
        on_shift: :__ibex_fast_path_on_shift,
        on_shift_location: :__ibex_fast_path_on_shift_location,
        on_reduce: :__ibex_fast_path_on_reduce,
        on_reduce_location: :__ibex_fast_path_on_reduce_location,
        token_to_str: :__ibex_fast_path_token_to_str
      }.freeze #: Hash[Symbol, Symbol]
      ERROR_ACTION = [:error].freeze #: [:error]
      SYNC_RECOVER_ACTION = [:sync_recover].freeze #: [:sync_recover]
      CONTINUE_OUTCOME = [:continue].freeze #: [:continue]
      REPAIR_PENDING_OUTCOME = [:repair_pending].freeze #: [:repair_pending]
      TERMINAL_OUTCOMES = %i[accepted done].freeze #: Array[Symbol]
      COMPACT_ACCEPTED = Object.new.freeze #: Object
      COMPACT_YIELD = Object.new.freeze #: Object
      # Returning from the driver this often lets YJIT, which compiles at method entry, reach the loop.
      COMPACT_TOKENS_PER_CALL = 500 #: Integer
      empty_row = {} # @type var empty_row: Hash[Integer, runtime_value]
      empty_location_names = {} # @type var empty_location_names: Hash[Symbol, Integer]
      empty_locations = [] # @type var empty_locations: Array[runtime_value]
      empty_green_trivia = [] # @type var empty_green_trivia: Array[CST::GreenTrivia]

      EMPTY_ROW = empty_row.freeze #: Hash[Integer, runtime_value]
      EMPTY_LOCATION_NAMES = empty_location_names.freeze #: Hash[Symbol, Integer]
      EMPTY_LOCATIONS = empty_locations.freeze #: Array[runtime_value]
      EMPTY_GREEN_TRIVIA = empty_green_trivia.freeze #: Array[CST::GreenTrivia]
      private_constant :ERROR_ACTION, :SYNC_RECOVER_ACTION, :CONTINUE_OUTCOME, :REPAIR_PENDING_OUTCOME,
                       :TERMINAL_OUTCOMES, :COMPACT_ACCEPTED, :COMPACT_YIELD, :COMPACT_TOKENS_PER_CALL,
                       :FAST_PATH_HOOK_NAMES, :FAST_PATH_HOOK_REFERENCES,
                       :FastPathMutationTracker, :FastPathClassMutationTracker

      # @rbs @yydebug: bool
      # @rbs @yydebug_output: IO
      # @rbs @runtime_source: runtime_value
      # @rbs @state_stack: Array[Integer]
      # @rbs @value_stack: Array[runtime_value]
      # @rbs @vstack: Array[runtime_value]
      # @rbs @racc_vstack: Array[runtime_value]
      # @rbs @location_stack: Array[runtime_value]?
      # @rbs @lookahead: runtime_value
      # @rbs @lookahead_value: runtime_value
      # @rbs @lookahead_location: runtime_value
      # @rbs @recovery_shifts: Integer
      # @rbs @recovery_location: runtime_value
      # @rbs @semantic_error: bool
      # @rbs @accept_requested: bool
      # @rbs @unknown_token_id: Integer?
      # @rbs @unknown_token_name: String?
      # @rbs @push_status: :idle | :active | :finished
      # @rbs @driver_status: :idle | :pull | :push
      # @rbs @runtime_driver_thread: Thread?
      # @rbs @runtime_observers: Hash[Observation::Subscription, Proc]?
      # @rbs @runtime_step_observers: Hash[Observation::Subscription, Proc]?
      # @rbs @runtime_event_sequence: Integer
      # @rbs @runtime_lookahead_token_display: String?
      # @rbs @runtime_observation_mutex: Mutex
      # @rbs @repair_policy: RepairPolicy?
      # @rbs @repair_input_buffer: Array[RepairInput]?
      # @rbs @repair_selected: bool
      # The id of a production stands for its values when the parser has no locations.
      # @rbs @semantic_locations: (Array[runtime_value] | Integer)?
      # @rbs @semantic_location_names: Hash[Symbol, Integer]?
      # @rbs @semantic_result_location: LocationSpan?
      # @rbs @trace_value_printer: (^(runtime_value) -> runtime_value)?
      # @rbs @sync_recovery_context: Hash[Symbol, runtime_value]?
      # @rbs @sync_recovery_token_data: Hash[String, runtime_value]?
      # @rbs @sync_recovery_observers: Array[Proc]?
      # @rbs @green_builder: CST::GreenBuilder?
      # @rbs @green_kinds: CST::Kind?
      # @rbs @green_cache: CST::NodeCache?
      # @rbs @syntax_root: CST::SyntaxNode?
      # @rbs @syntax_diagnostics: Array[runtime_value]
      # @rbs @green_pending_skipped: Array[CST::GreenTrivia]
      # @rbs @resource_limits: ResourceLimits
      # @rbs @recovery_attempts: Integer
      # @rbs @runtime_parser_tables: Hash[Symbol, runtime_value]?
      # @rbs @runtime_fast_path: bool
      # @rbs @runtime_fast_path_tracker_installed: bool
      # @rbs @runtime_fast_path_hooks_mutated: bool
      # @rbs @runtime_fast_path_singleton_ancestors: Array[Module]?
      # @rbs @syntax_only: bool
      # @rbs @green_cache_override: CST::NodeCache?
      # @rbs @green_token_states: Array[Symbol]
      # @rbs @green_memo_stack: Array[CST::ParseMemo::Entry]
      # @rbs @green_parse_memo_valid: bool
      # @rbs @green_initial_state: Integer
      # @rbs @syntax_parse_memo: CST::ParseMemo?
      # @rbs @green_reused_right_edge: bool
      # @rbs @incremental_reused_descendants: Integer

      attr_reader :syntax_parse_memo #: CST::ParseMemo?
      attr_reader :incremental_reused_descendants #: Integer

      # Report the trust boundary of syntax-only operations for this loaded
      # parser class. Current generated artifacts can contain user sections
      # and Ruby lexer actions, so they are always trusted application code.
      # @rbs skip
      def self.syntax_execution_profile
        :trusted_application_code
      end

      # Open a generated-language syntax session backed by the existing
      # incremental Red/Green CST engine. The execution profile must be passed
      # explicitly because generated lexer actions execute in this path.
      # @rbs skip
      def self.syntax_session(
        source,
        execution_profile: nil,
        resource_limits: nil,
        limits: nil,
        cancellation: nil,
        blender: true
      )
        SyntaxSession.new(
          self,
          source,
          execution_profile: execution_profile,
          resource_limits: resource_limits,
          limits: limits,
          cancellation: cancellation,
          blender: blender
        )
      end

      # Start a syntax-only incremental session backed by a generated lexer.
      # Parser production actions are suppressed, but generated lexer actions
      # still execute. The generated class is trusted application code, not a
      # sandbox.
      # @rbs (CST::SourceText source_text, ?resource_limits: ResourceLimits?, ?blender: bool) ->
      #   CST::IncrementalParseSession
      def self.incremental_session(source_text, resource_limits: nil, blender: true)
        require_relative "cst" unless defined?(Ibex::Runtime::CST::Kind)
        CST::IncrementalParseSession.new(
          self, source_text, resource_limits: resource_limits, blender: blender
        )
      end

      # @rbs (?resource_limits: ResourceLimits) -> void
      def initialize(resource_limits: ResourceLimits.new)
        validate_resource_limits!(resource_limits)
        initialize_runtime_state(resource_limits, preserve_existing: false)
      end

      # @rbs () -> bool
      def yydebug
        ensure_runtime_initialized!
        @yydebug
      end

      # @rbs (bool enabled) -> bool
      def yydebug=(enabled)
        ensure_runtime_initialized!
        @runtime_fast_path = false
        @yydebug = enabled
      end

      # @rbs (IO output) -> IO
      def yydebug_output=(output)
        ensure_runtime_initialized!
        @yydebug_output = output
      end

      # @rbs () -> RepairPolicy?
      def repair_policy
        ensure_runtime_initialized!
        @repair_policy
      end

      # @rbs () -> ResourceLimits
      def resource_limits
        ensure_runtime_initialized!
        @resource_limits
      end

      # Enable bounded automatic repair for the next parser session.
      # Assign nil to restore the compatible yacc-only behavior.
      # @rbs (RepairPolicy? policy) -> RepairPolicy?
      def repair_policy=(policy)
        ensure_runtime_initialized!
        unless policy.nil? || policy.is_a?(RepairPolicy)
          raise ArgumentError, "repair_policy must be an Ibex::Runtime::RepairPolicy or nil"
        end

        @runtime_observation_mutex.synchronize do
          ensure_driver_available_without_lock!
          if @push_status == :active
            raise ParseError, "(repair):1:1: repair_policy cannot change during an active push session"
          end

          @repair_policy = policy
        end
      end

      # Replace the limits used by future sessions.
      # @rbs (ResourceLimits limits) -> ResourceLimits
      def resource_limits=(limits)
        ensure_runtime_initialized!
        validate_resource_limits!(limits)

        @runtime_observation_mutex.synchronize do
          ensure_driver_available_without_lock!
          if @push_status == :active
            raise ParseError, "(resource):1:1: resource_limits cannot change during an active push session"
          end

          @resource_limits = limits
        end
      end

      # Pull tokens from `next_token` and execute parser production actions.
      # A generated-lexer `next_token` executes lexer actions; a handwritten
      # implementation does not invoke the generated lexer.
      # @rbs () -> runtime_value
      def do_parse
        drive_parser(nil)
      end

      # Parse through `next_token` and return both the semantic value and Red root.
      # Parser production actions execute. Generated lexer actions execute only
      # when `next_token` is supplied by the generated lexer.
      # @rbs () -> CST::ParseResult
      def parse_with_syntax
        syntax_parse_result(do_parse)
      end

      # Return the Red source-file root built by the most recent CST parse.
      # @rbs () -> CST::SyntaxNode?
      def syntax_root
        ensure_runtime_initialized!
        @syntax_root
      end

      # Parse tokens yielded by `receiver.method_id` and execute parser
      # production actions. This caller-fed path does not invoke generated
      # lexer actions.
      # @rbs (runtime_value receiver, Symbol method_id) -> runtime_value
      def yyparse(receiver, method_id)
        finished = false
        stream = Fiber.new do
          receiver.__send__(method_id, &lambda { |token = nil, value = nil|
            Fiber.yield(value.nil? || token.is_a?(Array) ? token : [token, value])
          })
          nil
        ensure
          finished = true
        end
        drive_parser(-> { stream.resume unless finished })
      end

      # Supply one token to a caller-driven parser session.
      # Committed reductions execute parser production actions; this token-fed
      # path does not invoke generated lexer actions.
      # Returns `:need_more` after consuming it, `[:accepted, result]` after
      # acceptance, or `[:rejected, result]` after recovery terminates.
      # @rbs (runtime_value token, ?runtime_value value, ?runtime_value location) -> runtime_value
      def push(token, value = nil, location = nil)
        raise ParseError, "(input):1:1: push requires a token; call finish for EOF" unless token

        run_push_driver do
          start_push_session
          refresh_runtime_fast_path_after_user_code!
          if @repair_policy
            enqueue_or_assign_repair_input(repair_input(token, value, location))
          else
            @lookahead = internal_token_id(token)
            @lookahead_value = value
            @lookahead_location = location
            @runtime_fast_path = false unless nil.equal?(location)
            materialize_compatible_lookahead
          end
          run_push_lookahead
        end
      end

      # Supply EOF to a caller-driven parser session and return its result.
      # Committed reductions execute parser production actions; this token-fed
      # path does not invoke generated lexer actions.
      # @rbs (?location: runtime_value) -> runtime_value
      def finish(location: nil)
        run_push_driver do
          start_push_session
          refresh_runtime_fast_path_after_user_code!
          if @repair_policy
            enqueue_or_assign_repair_input(
              RepairInput.new(token_id: EOF_TOKEN, token_name: token_to_str(EOF_TOKEN), value: nil, location: location)
            )
          else
            @lookahead = EOF_TOKEN
            @lookahead_value = nil
            @lookahead_location = location
            @runtime_fast_path = false unless nil.equal?(location)
            materialize_compatible_lookahead
          end
          outcome = run_push_lookahead
          return outcome.fetch(1) if outcome.is_a?(Array)

          raise ParseError, "(input):1:1: parser requested input after EOF"
        end
      end

      # Discard a caller-driven session so this parser can accept a new one.
      # @rbs () -> nil
      def reset_push
        ensure_runtime_initialized!
        @runtime_observation_mutex.synchronize do
          ensure_driver_available_without_lock!
          @push_status = :idle
          @runtime_source = nil
          # steep:ignore:start
          reset_parse_session_state!
          # steep:ignore:end
          @lookahead = NO_LOOKAHEAD
          @lookahead_value = nil
          @lookahead_location = nil
          @runtime_lookahead_token_display = nil
          @repair_input_buffer = nil
          @repair_selected = false
          @runtime_parser_tables = nil
          @runtime_fast_path = false
        end
        nil
      end

      # Override in pull parsers. Return `[token, value]`,
      # `[token, value, location]`, `false`, or `nil`.
      # @rbs () -> ([runtime_value, runtime_value] | [runtime_value, runtime_value, runtime_value] | false | nil)
      def next_token
        raise NotImplementedError, "(input):1:1: next_token must be implemented"
      end

      # Override to recover from syntax errors. The default raises unless a
      # bounded automatic repair has already been selected.
      # @rbs (Integer token_id, runtime_value value, Array[runtime_value] value_stack) -> runtime_value
      def on_error(token_id, value, _value_stack)
        return if @repair_selected
        return if cst_enabled?

        expected = expected_tokens
        token_name = token_to_str(token_id)
        state = @state_stack.last
        configured = parser_tables.fetch(:error_messages, EMPTY_ROW)[state]
        error_id, detail = configured_error_message(configured)
        raise ParseError.new(
          token_id: token_id,
          token_name: token_name,
          token_value: value,
          expected_tokens: expected,
          location: @lookahead_location,
          state: state,
          suggestions: token_suggestions(token_name, expected),
          error_id: error_id,
          detail: detail
        )
      end

      # Called after an ordinary input token is shifted. Override to observe
      # the internal token id, semantic value, and destination state.
      # @rbs (Integer token_id, runtime_value value, Integer state) -> void
      def on_shift(_token_id, _value, _state); end

      # Location-aware shift observer. The compatible hook above retains its
      # original signature and runs first.
      # @rbs (Integer token_id, runtime_value value, Integer state, runtime_value location) -> void
      def on_shift_location(_token_id, _value, _state, _location); end

      # Called after a production's semantic action and goto are committed.
      # Override to observe its id, RHS values, and semantic result.
      # @rbs (Integer production_id, Array[runtime_value] values, runtime_value result) -> void
      def on_reduce(_production_id, _values, _result); end

      # Location-aware reduction observer.
      # @rbs (Integer production_id, Array[runtime_value] values, runtime_value result,
      #   Array[runtime_value] locations, runtime_value result_location) -> void
      def on_reduce_location(_production_id, _values, _result, _locations, _result_location); end

      # Called after the synthetic error token enters a recovery state.
      # The payload describes the original error before recovery popped stacks.
      # @rbs (Integer token_id, runtime_value value, Array[runtime_value] value_stack) -> void
      def on_error_recover(_token_id, _value, _value_stack); end

      # Location-aware recovery observer.
      # @rbs (Integer token_id, runtime_value value, Array[runtime_value] value_stack,
      #   runtime_value location, Integer state) -> void
      def on_error_recover_location(_token_id, _value, _value_stack, _location, _state); end

      # Called when yacc recovery discards an application token.
      # @rbs (Integer token_id, runtime_value value, runtime_value location, Symbol reason) -> void
      def on_discard(_token_id, _value, _location, _reason); end

      # Install an opt-in value formatter for human-readable yydebug traces.
      # @rbs ((^(runtime_value) -> runtime_value)? printer) -> (^(runtime_value) -> runtime_value)?
      def trace_value_printer=(printer)
        ensure_runtime_initialized!
        unless printer.nil? || printer.respond_to?(:call)
          raise ArgumentError, "trace value printer must respond to call or be nil"
        end

        @trace_value_printer = printer
      end

      # Called once after a repair is selected and before its edited token
      # prefix is replayed through normal parser actions.
      # @rbs (RepairPlan plan) -> void
      def on_repair(_plan); end

      # Return a human-readable name for an internal token id.
      # @rbs (Integer token_id) -> String
      def token_to_str(token_id)
        return @unknown_token_name || token_id.to_s if token_id == @unknown_token_id

        parser_tables.fetch(:token_names).fetch(token_id) { token_id.to_s }
      end

      # Enter error recovery from a semantic action without calling `on_error`.
      # @rbs () -> nil
      def yyerror
        @runtime_fast_path = false
        @semantic_error = true
        nil
      end

      # Leave error recovery immediately.
      # @rbs () -> nil
      def yyerrok
        @recovery_shifts = 0
        nil
      end

      # Accept immediately after the current semantic action completes.
      # @rbs () -> nil
      def yyaccept
        @runtime_fast_path = false
        @accept_requested = true
        nil
      end

      # Return token names accepted in the current parser state.
      # @rbs () -> Array[String]
      def expected_tokens
        ensure_runtime_initialized!
        return expected_tokens_exact if parser_tables[:exact_expected_tokens]
        return [] if @state_stack.empty?

        state = @state_stack.last
        parser_tables.fetch(:token_names).keys.filter_map do |token_id|
          action = table_lookup(parser_tables.fetch(:actions), state, token_id) || default_action(state) || ERROR_ACTION
          token_to_str(token_id) unless error_action?(action) || token_id == ERROR_TOKEN
        end
      end

      # Return token names that survive all required default reductions.
      # Semantic actions are not evaluated during this lookahead correction.
      # @rbs () -> Array[String]
      def expected_tokens_exact
        ensure_runtime_initialized!
        return [] if @state_stack.empty?

        parser_tables.fetch(:token_names).keys.filter_map do |token_id|
          next if token_id == ERROR_TOKEN

          token_to_str(token_id) if exact_lookahead_accepted?(token_id)
        end
      end

      # Return the location of a one-based RHS position or named reference
      # while a semantic action is running.
      # @rbs (Integer | Symbol | String reference) -> runtime_value
      def loc(reference)
        locations = @semantic_locations
        raise ParseError, "(runtime):1:1: loc is only available inside a semantic action" unless locations

        names = @semantic_location_names
        if locations.is_a?(Integer)
          production = parser_tables.fetch(:productions).fetch(locations)
          locations = Array.new(production.fetch(:length))
          names = production[:location_names]
        end
        index = if reference.is_a?(Integer)
                  raise ArgumentError, "location index must be positive" unless reference.positive?

                  reference - 1
                else
                  (names || EMPTY_LOCATION_NAMES).fetch(reference.to_sym) do
                    raise ArgumentError, "unknown named location #{reference.inspect}"
                  end
                end
        locations.fetch(index) { raise ArgumentError, "location index #{reference.inspect} is outside the RHS" }
      end

      # Return the synthesized span of the reduction being evaluated.
      # @rbs () -> runtime_value
      def result_loc
        unless @semantic_locations
          raise ParseError, "(runtime):1:1: result_loc is only available inside a semantic action"
        end

        @semantic_result_location
      end

      private

      alias __ibex_fast_path_on_shift on_shift
      alias __ibex_fast_path_on_shift_location on_shift_location
      alias __ibex_fast_path_on_reduce on_reduce
      alias __ibex_fast_path_on_reduce_location on_reduce_location
      alias __ibex_fast_path_token_to_str token_to_str

      # Racc-generated parsers commonly define an application initializer
      # without calling super. Complete only missing runtime state so those
      # initializers retain values they deliberately configured.
      # @rbs () -> void
      def ensure_runtime_initialized!
        return if defined?(@runtime_observation_mutex) && @runtime_observation_mutex

        limits = if defined?(@resource_limits) && @resource_limits.is_a?(ResourceLimits)
                   @resource_limits
                 else
                   ResourceLimits.new
                 end
        initialize_runtime_state(limits, preserve_existing: true)
      end

      # rubocop:disable Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity
      # The explicit branches keep every runtime ivar typed while preserving application-owned values.
      # @rbs (ResourceLimits resource_limits, preserve_existing: bool) -> void
      def initialize_runtime_state(resource_limits, preserve_existing:)
        # steep:ignore:start
        initialize_parse_session_state!(preserve_existing)
        # steep:ignore:end
        @resource_limits = resource_limits unless preserve_existing && defined?(@resource_limits)
        @yydebug = false unless preserve_existing && defined?(@yydebug)
        @yydebug_output = $stderr unless preserve_existing && defined?(@yydebug_output)
        @runtime_source = nil unless preserve_existing && defined?(@runtime_source)
        @lookahead = NO_LOOKAHEAD unless preserve_existing && defined?(@lookahead)
        @lookahead_value = nil unless preserve_existing && defined?(@lookahead_value)
        @lookahead_location = nil unless preserve_existing && defined?(@lookahead_location)
        @recovery_shifts = 0 unless preserve_existing && defined?(@recovery_shifts)
        @semantic_error = false unless preserve_existing && defined?(@semantic_error)
        @accept_requested = false unless preserve_existing && defined?(@accept_requested)
        @unknown_token_id = nil unless preserve_existing && defined?(@unknown_token_id)
        @push_status = :idle unless preserve_existing && defined?(@push_status)
        @driver_status = :idle unless preserve_existing && defined?(@driver_status)
        @runtime_driver_thread = nil unless preserve_existing && defined?(@runtime_driver_thread)
        @runtime_observers = nil unless preserve_existing && defined?(@runtime_observers)
        @runtime_step_observers = nil unless preserve_existing && defined?(@runtime_step_observers)
        @runtime_event_sequence = 0 unless preserve_existing && defined?(@runtime_event_sequence)
        @runtime_lookahead_token_display = nil unless preserve_existing && defined?(@runtime_lookahead_token_display)
        @runtime_observation_mutex = Mutex.new unless preserve_existing && defined?(@runtime_observation_mutex)
        @repair_policy = nil unless preserve_existing && defined?(@repair_policy)
        @repair_input_buffer = nil unless preserve_existing && defined?(@repair_input_buffer)
        @repair_selected = false unless preserve_existing && defined?(@repair_selected)
        unless preserve_existing && defined?(@repair_search_results)
          @repair_search_results = [] #: Array[RepairSearchResult]
        end
        @semantic_locations = nil unless preserve_existing && defined?(@semantic_locations)
        @semantic_location_names = nil unless preserve_existing && defined?(@semantic_location_names)
        @semantic_result_location = nil unless preserve_existing && defined?(@semantic_result_location)
        @trace_value_printer = nil unless preserve_existing && defined?(@trace_value_printer)
        @sync_recovery_context = nil unless preserve_existing && defined?(@sync_recovery_context)
        @sync_recovery_token_data = nil unless preserve_existing && defined?(@sync_recovery_token_data)
        @sync_recovery_observers = nil unless preserve_existing && defined?(@sync_recovery_observers)
        @green_builder = nil unless preserve_existing && defined?(@green_builder)
        @green_kinds = nil unless preserve_existing && defined?(@green_kinds)
        @green_cache = nil unless preserve_existing && defined?(@green_cache)
        @syntax_root = nil unless preserve_existing && defined?(@syntax_root)
        @syntax_diagnostics = EMPTY_LOCATIONS unless preserve_existing && defined?(@syntax_diagnostics)
        @green_pending_skipped = EMPTY_GREEN_TRIVIA unless preserve_existing && defined?(@green_pending_skipped)
        @recovery_attempts = 0 unless preserve_existing && defined?(@recovery_attempts)
        @runtime_parser_tables = nil unless preserve_existing && defined?(@runtime_parser_tables)
        @runtime_fast_path = false unless preserve_existing && defined?(@runtime_fast_path)
        @runtime_fast_path_tracker_installed = false unless
          preserve_existing && defined?(@runtime_fast_path_tracker_installed)
        @runtime_fast_path_hooks_mutated = false unless
          preserve_existing && defined?(@runtime_fast_path_hooks_mutated)
        @runtime_fast_path_singleton_ancestors = nil unless
          preserve_existing && defined?(@runtime_fast_path_singleton_ancestors)
        @syntax_only = false unless preserve_existing && defined?(@syntax_only)
        @green_cache_override = nil unless preserve_existing && defined?(@green_cache_override)
        @green_token_states = EMPTY_LOCATIONS unless preserve_existing && defined?(@green_token_states)
        @green_memo_stack = EMPTY_LOCATIONS unless preserve_existing && defined?(@green_memo_stack)
        @green_parse_memo_valid = false unless preserve_existing && defined?(@green_parse_memo_valid)
        @green_initial_state = 0 unless preserve_existing && defined?(@green_initial_state)
        @syntax_parse_memo = nil unless preserve_existing && defined?(@syntax_parse_memo)
        @green_reused_right_edge = false unless preserve_existing && defined?(@green_reused_right_edge)
        @incremental_reused_descendants = 0 unless
          preserve_existing && defined?(@incremental_reused_descendants)
      end
      # rubocop:enable Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/MethodLength, Metrics/PerceivedComplexity

      # @rbs (ResourceLimits resource_limits) -> void
      def validate_resource_limits!(resource_limits)
        return if resource_limits.is_a?(ResourceLimits)

        raise ArgumentError, "resource_limits must be an Ibex::Runtime::ResourceLimits"
      end

      # Keep the two historical value-stack names as read-compatible aliases.
      # Applications must not mutate or replace these internal arrays.
      # @rbs (Array[runtime_value] values) -> void
      def install_value_stack(values)
        @parse_session_state.replace_value_stack!(values)
        @value_stack = values
        @vstack = values
        @racc_vstack = values
      end

      # @rbs skip
      # steep:ignore:start
      def initialize_parse_session_state!(preserve_existing)
        return if preserve_existing && defined?(@parse_session_state) && @parse_session_state

        state_stack = if preserve_existing && defined?(@state_stack)
                        @state_stack
                      else
                        [] #: Array[Integer]
                      end
        value_stack = if preserve_existing && defined?(@value_stack)
                        @value_stack
                      else
                        [] #: Array[runtime_value]
                      end
        location_stack = preserve_existing && defined?(@location_stack) ? @location_stack : nil
        @parse_session_state = ParseSessionState.new
        @parse_session_state.replace!(state_stack, value_stack, location_stack)
        @state_stack = @parse_session_state.state_stack
        install_value_stack(@parse_session_state.value_stack)
        install_location_stack(@parse_session_state.location_stack)
      end
      # steep:ignore:end

      # @rbs skip
      # steep:ignore:start
      def reset_parse_session_state!
        @parse_session_state.reset!
        @state_stack = @parse_session_state.state_stack
        install_value_stack(@parse_session_state.value_stack)
        install_location_stack(@parse_session_state.location_stack)
      end
      # steep:ignore:end

      # @rbs skip
      # steep:ignore:start
      def install_state_stack(state_stack)
        @parse_session_state.replace!(
          state_stack, @parse_session_state.value_stack, @parse_session_state.location_stack
        )
        @state_stack = state_stack
      end
      # steep:ignore:end

      # @rbs skip
      # steep:ignore:start
      def install_location_stack(location_stack)
        @parse_session_state.replace_location_stack!(location_stack)
        @location_stack = location_stack
      end
      # steep:ignore:end

      # @rbs (Integer token_id) -> bool
      def exact_lookahead_accepted?(token_id)
        stack = @state_stack.dup
        seen = {} #: Hash[Array[Integer], bool]
        remaining = exact_lookahead_step_budget(stack.length)
        loop do
          return false unless remaining.positive?
          return false if seen.key?(stack)

          remaining -= 1
          seen[stack.dup.freeze] = true
          state = stack.last
          action = table_lookup(parser_tables.fetch(:actions), state, token_id) || default_action(state) || ERROR_ACTION
          case action.first
          when :shift, :accept then return true
          when :error then return false
          end
          return false unless action.first == :reduce
          return false unless exact_reduction_applied?(stack, action.fetch(1))
        end
      end

      # @rbs (Integer stack_depth) -> Integer
      def exact_lookahead_step_budget(stack_depth)
        tables = parser_tables
        production_count = tables.fetch(:productions).length
        unless production_count.is_a?(Integer)
          raise ParseError, "(tables):1:1: parser table production count must be an Integer"
        end

        (stack_depth + parser_state_count(tables) + 1) * (production_count + 1)
      end

      # @rbs (Hash[Symbol, runtime_value] tables) -> Integer
      def parser_state_count(tables)
        state_count = tables[:state_count]
        return state_count if state_count.is_a?(Integer)

        actions = tables.fetch(:actions)
        state_count = actions.respond_to?(:row_count) ? actions.row_count : actions.length
        return state_count if state_count.is_a?(Integer)

        raise ParseError, "(tables):1:1: parser table state count must be an Integer"
      end

      # @rbs (Array[Integer] stack, Integer production_id) -> bool
      def exact_reduction_applied?(stack, production_id)
        production = parser_tables.fetch(:productions).fetch(production_id)
        length = production.fetch(:length)
        return false if length >= stack.length

        if length.is_a?(Integer)
          if length.negative?
            stack.pop(length)
            return false
          end

          remaining = length
          while remaining.positive?
            stack.pop
            remaining -= 1
          end
        else
          stack.pop(length)
        end
        target = table_lookup(parser_tables.fetch(:gotos), stack.last, production.fetch(:lhs))
        return false unless target

        stack << target
        true
      end

      # @rbs (runtime_value source, ?initial_state: Integer?) -> runtime_value
      def drive_parser(source, initial_state: nil)
        ensure_runtime_initialized!
        @runtime_observation_mutex.synchronize do
          ensure_driver_available_without_lock!
          if @push_status == :active
            raise ParseError, "(input):1:1: cannot start another parser driver during an active push session"
          end

          @driver_status = :pull
          @runtime_driver_thread = Thread.current
        end

        begin
          prepare_parse(source, initial_state: initial_state)
          tables = @runtime_parser_tables
          if tables && compact_fast_driver_eligible?(tables)
            fast_outcome = run_compact_fast_parser(tables)
            return @value_stack.last if fast_outcome.equal?(COMPACT_ACCEPTED)
            return fast_outcome.fetch(1) if fast_outcome.is_a?(Array) &&
                                            TERMINAL_OUTCOMES.include?(fast_outcome[0])
          end
          run_parser_steps(tables)
        ensure
          @runtime_source = nil
          @runtime_parser_tables = nil
          @runtime_fast_path = false
          release_driver
        end
      end

      # @rbs (Hash[Symbol, runtime_value]? tables) -> runtime_value
      def run_parser_steps(tables)
        compact_tables = tables if tables && compact_driver_eligible?(tables)
        loop do
          outcome = drive_compact_parser(compact_tables) if compact_tables
          outcome ||= perform(action_for_current_state)
          case outcome[0]
          when :accepted, :done then return outcome[1]
          end
        end
      end

      # @rbs (Hash[Symbol, runtime_value] tables) -> runtime_value
      def run_compact_fast_parser(tables)
        outcome = drive_compact_fast_parser(tables)
        outcome = drive_compact_fast_parser(tables) while outcome.equal?(COMPACT_YIELD)
        outcome
      end

      # Generated compact tables can keep the unobserved, location-free pull
      # loop on their frozen displacement arrays. Any extension boundary or
      # exceptional table shape returns control to the generic driver without
      # replaying a committed action.
      # rubocop:disable Metrics/AbcSize, Metrics/BlockNesting, Metrics/CyclomaticComplexity
      # rubocop:disable Metrics/MethodLength, Metrics/PerceivedComplexity
      # Direct comparisons avoid predicate-method dispatch inside the parser loop.
      # rubocop:disable Style/BitwisePredicate, Style/NumericPredicate
      # @rbs (Hash[Symbol, runtime_value] tables, ?Integer remaining_tokens) -> runtime_value
      def drive_compact_fast_parser(tables, remaining_tokens = COMPACT_TOKENS_PER_CALL)
        actions = tables.fetch(:actions)
        gotos = tables.fetch(:gotos)
        productions = tables.fetch(:productions)
        default_codes = tables.fetch(:compact_default_actions)
        eager_reductions = tables.fetch(:eager_reductions, EMPTY_ROW)
        token_ids = tables.fetch(:tokens)
        dense_action_codes = actions.dense_codes
        action_column_count = actions.column_count
        dense_goto_values = gotos.dense_values
        goto_dense_width = gotos.dense_width
        return unless dense_action_codes && action_column_count &&
                      dense_goto_values && goto_dense_width &&
                      (tables[:compact_action_encoding] == :signed || default_codes.empty?)

        production_lhs_ids = productions.lhs_ids
        production_lengths = productions.lengths
        production_actions = productions.actions
        production_flags = productions.flags
        borrowed_values_flag = Ibex::Tables::CompactProductions::BORROWED_VALUES_ACTION
        positional_action_flag = Ibex::Tables::CompactProductions::POSITIONAL_ACTION
        states = @state_stack
        values = @value_stack
        stack_limit = @resource_limits.max_stack_depth
        accept_code = Ibex::Tables::CompactActions::ACCEPT_CODE
        error_code = Ibex::Tables::CompactActions::ERROR_CODE
        shift_base = Ibex::Tables::CompactActions::SHIFT_BASE
        reduce_base = Ibex::Tables::CompactActions::REDUCE_BASE

        while @runtime_fast_path
          state = states[-1]
          unread = @lookahead.equal?(NO_LOOKAHEAD)
          eager = unread ? eager_reductions[state] : nil #: [Symbol, Integer]?
          if unread && !eager
            return COMPACT_YIELD if remaining_tokens == 0

            remaining_tokens -= 1
            source = @runtime_source

            token = begin
              source ? source.call : next_token
            rescue StopIteration
              false
            end
            @runtime_fast_path = false if
              @yydebug || @runtime_observers || @repair_policy || @location_stack ||
              @semantic_error || @accept_requested
            if token
              external_token, @lookahead_value, @lookahead_location = token
              if external_token
                token_id = token_ids[external_token]
                if token_id
                  @lookahead = token_id
                else
                  @unknown_token_name = external_token.inspect
                  @unknown_token_id = -external_token.object_id.abs
                  @lookahead = @unknown_token_id
                end
              else
                @lookahead = EOF_TOKEN
              end
            else
              @lookahead = EOF_TOKEN
              @lookahead_value = nil
              @lookahead_location = nil
            end
            @runtime_fast_path = false unless nil.equal?(@lookahead_location)
            unless @runtime_fast_path
              materialize_compatible_lookahead
              return
            end
          end
          if eager
            code = reduce_base - eager[1]
          else
            return if @unknown_token_id == @lookahead

            code = nil
            # Tokens without any table action have ids past the last column.
            code = dense_action_codes[(state * action_column_count) + @lookahead] if
              @lookahead < action_column_count
            code ||= default_codes[state]
            return unless code
          end

          if code == accept_code
            return COMPACT_ACCEPTED
          elsif code == error_code
            return
          elsif code > 0
            ensure_stack_capacity! if states.length >= stack_limit
            states << (code - shift_base)
            values << @lookahead_value
            @lookahead = NO_LOOKAHEAD
            @lookahead_location = nil
            @runtime_lookahead_token_display = nil
          else
            production_id = reduce_base - code
            lhs = production_lhs_ids[production_id]
            length = production_lengths[production_id]
            return unless length <= values.length && length < states.length

            semantic_action = production_actions[production_id]
            if !semantic_action && length == 1
              goto_row = states[-2]
              next_state = dense_goto_values[(goto_row * goto_dense_width) + lhs]
              raise ParseError, "(tables):1:1: missing goto for production #{production_id}" if next_state.nil?

              states[-1] = next_state
              next
            end
            hook_values = EMPTY_LOCATIONS
            if semantic_action
              flags = production_flags[production_id]
              positional_action = (flags & positional_action_flag) != 0
              if positional_action
                case length
                when 1
                  value0 = values[-1]
                when 2
                  value0 = values[-2]
                  value1 = values[-1]
                when 3
                  value0 = values[-3]
                  value1 = values[-2]
                  value2 = values[-1]
                when 4
                  value0 = values[-4]
                  value1 = values[-3]
                  value2 = values[-2]
                  value3 = values[-1]
                end
              else
                reduction_values = values.last(length)
                hook_values = if (flags & borrowed_values_flag) == 0
                                reduction_values.dup
                              else
                                reduction_values
                              end
              end
            else
              positional_action = false
              result = length.zero? ? nil : values[-length]
            end

            case length
            when 0
              nil
            when 1
              states.pop
              values.pop
            when 2
              states.pop
              states.pop
              values.pop
              values.pop
            when 3
              states.pop
              states.pop
              states.pop
              values.pop
              values.pop
              values.pop
            when 4
              states.pop
              states.pop
              states.pop
              states.pop
              values.pop
              values.pop
              values.pop
              values.pop
            else
              remaining = length
              while remaining > 0
                states.pop
                values.pop
                remaining -= 1
              end
            end

            if semantic_action
              @semantic_locations = production_id
              begin
                result = if positional_action
                           case length
                           when 0 then __send__(semantic_action)
                           when 1 then __send__(semantic_action, value0)
                           when 2 then __send__(semantic_action, value0, value1)
                           when 3 then __send__(semantic_action, value0, value1, value2)
                           when 4 then __send__(semantic_action, value0, value1, value2, value3)
                           end
                         else
                           __send__(semantic_action, reduction_values)
                         end
              ensure
                @semantic_locations = nil
              end
              @runtime_fast_path = false if
                @yydebug || @runtime_observers || @repair_policy || @location_stack ||
                @semantic_error || @accept_requested
            end

            goto_row = states[-1]
            next_state = dense_goto_values[(goto_row * goto_dense_width) + lhs]
            raise ParseError, "(tables):1:1: missing goto for production #{production_id}" if next_state.nil?

            ensure_stack_capacity! if states.length >= stack_limit
            states << next_state
            location_stack = @location_stack
            location_stack << nil if location_stack
            values << result
            if semantic_action
              trace_reduction(production_id, length, lhs, result, next_state) if @yydebug
              unless @runtime_fast_path
                if positional_action
                  case length
                  when 0 then hook_values = EMPTY_LOCATIONS
                  when 1 then hook_values = [value0]
                  when 2 then hook_values = [value0, value1]
                  when 3 then hook_values = [value0, value1, value2]
                  when 4 then hook_values = [value0, value1, value2, value3]
                  end
                end
                lookup = Object.instance_method(:method)
                unless runtime_method_unchanged?(lookup, :on_reduce, :__ibex_fast_path_on_reduce)
                  on_reduce(production_id, hook_values, result)
                end
                unless runtime_method_unchanged?(lookup, :on_reduce_location, :__ibex_fast_path_on_reduce_location)
                  on_reduce_location(production_id, hook_values, result, Array.new(length), nil)
                end
              end
              return accept_reduction(result) if @accept_requested
              return recover(report: false) if @semantic_error

              next
            end
          end
        end
        nil
      end
      # rubocop:enable Metrics/AbcSize, Metrics/BlockNesting, Metrics/CyclomaticComplexity
      # rubocop:enable Metrics/MethodLength, Metrics/PerceivedComplexity
      # rubocop:enable Style/BitwisePredicate, Style/NumericPredicate

      # Run compact-table steps that the fast driver cannot take because the parser has locations or hooks.
      # Every step commits the same state and calls the same hooks as the generic driver. Returning nil hands the
      # next step to the generic driver.
      # rubocop:disable Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/MethodLength
      # rubocop:disable Metrics/PerceivedComplexity
      # @rbs (Hash[Symbol, runtime_value] tables) -> runtime_value
      def drive_compact_parser(tables)
        return if @yydebug || @runtime_observers

        action_codes = tables.fetch(:actions).dense_codes
        action_columns = tables.fetch(:actions).column_count
        goto_states = tables.fetch(:gotos).dense_values
        goto_columns = tables.fetch(:gotos).dense_width
        productions = tables.fetch(:productions)
        default_codes = tables.fetch(:compact_default_actions)
        eager_reductions = tables.fetch(:eager_reductions, EMPTY_ROW)
        shift_base = Ibex::Tables::CompactActions::SHIFT_BASE
        reduce_base = Ibex::Tables::CompactActions::REDUCE_BASE
        states = @state_stack
        values = @value_stack
        stack_limit = @resource_limits.max_stack_depth
        # Installing the tracker costs more than it saves for a shorter input.
        remaining_tokens = @runtime_fast_path_tracker_installed ? COMPACT_TOKENS_PER_CALL : 100
        hooks_unchanged = @runtime_fast_path_tracker_installed && runtime_fast_path_hooks_eligible?

        until @yydebug || @runtime_observers || @repair_policy || @sync_recovery_context
          state = states[-1]
          if @lookahead.equal?(NO_LOOKAHEAD)
            eager = eager_reductions[state]
            unless eager
              return install_runtime_fast_path_tracker! if remaining_tokens.zero?

              remaining_tokens -= 1
              read_compatible_lookahead(display: !hooks_unchanged)
              next
            end
            code = reduce_base - eager[1]
          else
            token_id = @lookahead #: Integer
            return if token_id == @unknown_token_id || token_id >= action_columns

            code = action_codes[(state * action_columns) + token_id] || default_codes[state]
            return unless code
          end

          if code >= shift_base
            token_id = @lookahead #: Integer
            value = @lookahead_value
            location = @lookahead_location
            next_state = code - shift_base
            token_to_str(token_id) if !hooks_unchanged || @runtime_fast_path_hooks_mutated
            ensure_stack_capacity! if states.length >= stack_limit
            states << next_state
            push_location(location)
            values << value
            @lookahead = NO_LOOKAHEAD
            @lookahead_location = nil
            @runtime_lookahead_token_display = nil
            @recovery_shifts -= 1 if @recovery_shifts.positive?
            on_shift(token_id, value, next_state)
            on_shift_location(token_id, value, next_state, location)
            next
          end
          return if code > reduce_base

          production_id = reduce_base - code
          production = productions[production_id]
          length = production[:length]
          return unless length <= values.length && length < states.length

          reduction_values = values.pop(length)
          locations = pop_reduction_locations(length)
          remaining = length
          while remaining.positive?
            states.pop
            remaining -= 1
          end
          location = LocationSpan.for_reduction(locations, lookahead: @lookahead_location)
          action = production[:action]
          positional = production[:positional_action]
          hook_values = positional ? reduction_values : reduction_values.dup
          if action.nil?
            result = reduction_values[0]
          elsif positional || production[:values_action]
            @semantic_locations = locations
            @semantic_location_names = production[:location_names]
            @semantic_result_location = location
            begin
              result = positional ? __send__(action, *reduction_values) : __send__(action, reduction_values)
            ensure
              @semantic_locations = nil
              @semantic_location_names = nil
              @semantic_result_location = nil
            end
          else
            result = reduction_value(production_id, production, reduction_values, locations, location)
          end
          refresh_runtime_fast_path_after_user_code!
          next_state = goto_states[(states[-1] * goto_columns) + production[:lhs]]
          raise ParseError, "(tables):1:1: missing goto for production #{production_id}" if next_state.nil?

          ensure_stack_capacity! if states.length >= stack_limit
          states << next_state
          push_location(location)
          values << result
          trace_reduction(production_id, length, production[:lhs], result, next_state) if @yydebug
          on_reduce(production_id, hook_values, result)
          on_reduce_location(production_id, hook_values, result, locations, location)
          return accept_reduction(result) if @accept_requested
          return recover(report: false) if @semantic_error
        end
        nil
      end
      # rubocop:enable Metrics/AbcSize, Metrics/CyclomaticComplexity, Metrics/MethodLength
      # rubocop:enable Metrics/PerceivedComplexity

      # @rbs (Hash[Symbol, runtime_value]? tables) -> bool
      def compact_fast_driver_eligible?(tables)
        return false unless @runtime_fast_path && tables

        compact_tables?(tables) && tables.fetch(:productions).direct_values?
      end

      # @rbs (Hash[Symbol, runtime_value] tables) -> bool
      def compact_driver_eligible?(tables)
        return false if @syntax_only || tables[:cst] || !compact_tables?(tables)

        !tables.fetch(:actions).dense_codes.nil? && !tables.fetch(:gotos).dense_values.nil? &&
          (tables[:compact_action_encoding] == :signed || tables.fetch(:compact_default_actions).empty?)
      end

      # @rbs (Hash[Symbol, runtime_value] tables) -> bool
      def compact_tables?(tables)
        return false unless tables[:compact_fast_driver] == true
        return false unless defined?(Ibex::Tables::Compact)

        tables.fetch(:actions).instance_of?(Ibex::Tables::CompactActions) &&
          tables.fetch(:gotos).instance_of?(Ibex::Tables::Compact) &&
          tables.fetch(:productions).instance_of?(Ibex::Tables::CompactProductions)
      end

      # @rbs () -> void
      def start_push_session
        if @push_status == :finished
          raise ParseError, "(input):1:1: push session is finished; call reset_push before supplying more input"
        end
        return if @push_status == :active

        prepare_parse(-> { raise ParseError, "(input):1:1: push session needs another token" })
        @push_status = :active
      end

      # @rbs (Hash[Symbol, runtime_value] tables) -> runtime_value
      def drive_compact_push_lookahead(tables)
        return unless compact_fast_driver_eligible?(tables)

        outcome = drive_compact_fast_parser(tables, 0)
        return [:accepted, @value_stack.last] if outcome.equal?(COMPACT_ACCEPTED)

        outcome.is_a?(Array) ? outcome : CONTINUE_OUTCOME
      end

      # @rbs () -> runtime_value
      def run_push_lookahead
        outcome = drive_compact_push_lookahead(parser_tables)
        loop do
          outcome ||= perform(action_for_current_state)
          return :need_more if outcome.first == :repair_pending

          case outcome.first
          when :accepted
            finish_push_session
            return [:accepted, outcome.fetch(1)]
          when :done
            finish_push_session
            return [:rejected, outcome.fetch(1)]
          end
          outcome = nil
          next unless @lookahead.equal?(NO_LOOKAHEAD)

          repair_buffer = @repair_input_buffer
          next if repair_buffer && !repair_buffer.empty?
          next if parser_tables.fetch(:eager_reductions, EMPTY_ROW)[@state_stack.last]

          return :need_more
        end
      end

      # @rbs () { () -> runtime_value } -> runtime_value
      def run_push_driver
        ensure_runtime_initialized!
        @runtime_observation_mutex.synchronize do
          ensure_driver_available_without_lock!
          @driver_status = :push
          @runtime_driver_thread = Thread.current
        end
        begin
          yield
        rescue StandardError
          finish_push_session
          raise
        ensure
          release_driver
        end
      end

      # @rbs () -> void
      def ensure_driver_available_without_lock!
        return if @driver_status == :idle

        raise ParseError, "(input):1:1: parser driver is already running"
      end

      # @rbs () -> void
      def release_driver
        @runtime_observation_mutex.synchronize do
          @driver_status = :idle
          @runtime_driver_thread = nil
        end
      end

      # @rbs () -> void
      def finish_push_session
        @push_status = :finished
        @runtime_source = nil
        @lookahead = NO_LOOKAHEAD
        @lookahead_location = nil
        @repair_input_buffer = nil
        @repair_selected = false
        @runtime_parser_tables = nil
        @runtime_fast_path = false
        clear_sync_recovery
      end

      # @rbs ((^() -> runtime_value)? source, ?initial_state: Integer?) -> void
      def prepare_parse(source, initial_state: nil)
        @runtime_parser_tables = load_parser_tables
        tables = validate_parser_table_format!
        initial_state = resolve_initial_state(tables, initial_state)

        @runtime_source = source
        @state_stack.clear << initial_state
        @value_stack.clear
        initialize_runtime_fast_path(tables)
        @lookahead = NO_LOOKAHEAD
        @lookahead_value = nil
        @lookahead_location = nil
        @runtime_lookahead_token_display = nil
        reset_parse_recovery_state
        @accept_requested = false
        @unknown_token_id = nil
        reset_cst_results(tables)
        @recovery_attempts = 0
        trace("start state #{initial_state}") if @yydebug
        @runtime_event_sequence = 0
        return unless @runtime_observers

        emit_runtime_event(
          :start,
          {
            "driver" => @driver_status.to_s,
            "initial_state" => initial_state,
            "table_format_version" => tables.fetch(:format_version),
            "grammar_digest" => tables[:grammar_digest],
            "state_count" => tables[:state_count],
            "production_count" => tables[:production_count]
          }
        )
      end

      # @rbs () -> void
      def reset_parse_recovery_state
        @recovery_shifts = 0
        @semantic_error = false
        @repair_input_buffer = @repair_policy ? [] : nil
        @repair_selected = false
        @repair_search_results = [] #: Array[RepairSearchResult]
        clear_sync_recovery
      end

      # @rbs (Hash[Symbol, runtime_value] tables, Integer? requested) -> Integer
      def resolve_initial_state(tables, requested)
        initial_state = requested || tables[:initial_state] || 0
        return initial_state if initial_state.is_a?(Integer) &&
                                initial_state.between?(0, parser_state_count(tables) - 1)

        raise ParseError, "(tables):1:1: parser initial state #{initial_state.inspect} is invalid"
      end

      # @rbs () -> Hash[Symbol, runtime_value]
      def validate_parser_table_format!
        tables = parser_tables
        unless tables.key?(:format_version)
          raise ParseError,
                "(tables):1:1: parser tables for #{self.class} are missing :format_version; " \
                "regenerate the parser with the installed Ibex version"
        end

        actual = tables.fetch(:format_version)
        unless SUPPORTED_PARSER_TABLE_FORMAT_VERSIONS.include?(actual)
          raise ParseError,
                "(tables):1:1: unsupported parser table format version #{actual.inspect} for #{self.class}; " \
                "runtime supports #{SUPPORTED_PARSER_TABLE_FORMAT_VERSIONS.join(', ')}; " \
                "regenerate the parser with the installed Ibex version"
        end

        validate_current_cst_tables!(tables)
        unless generated_action_contracts_validated?(tables)
          validate_generated_action_contracts!(tables)
          cache_generated_action_contracts!(tables)
        end
        tables
      end

      # @rbs (Hash[Symbol, runtime_value] tables) -> void
      def validate_current_cst_tables!(tables)
        cst = tables[:cst]
        return if cst.nil? || cst == false
        return if cst.is_a?(Hash)

        raise ParseError,
              "(tables):1:1: legacy CST parser tables are unsupported; " \
              "regenerate the parser with the installed Ibex version"
      end

      # Generated parser tables are deeply frozen before they can cross a
      # Ractor boundary. Their action-marker contract only needs one scan per
      # parser class and exact table object, including across parser instances.
      # Mutable application tables remain intentionally uncached.
      # @rbs (Hash[Symbol, runtime_value] tables) -> bool
      def generated_action_contracts_validated?(tables)
        return false unless generated_action_contract_cache_accessible?

        cached = self.class.instance_variable_get(:@__ibex_validated_parser_tables)
        cached.equal?(tables)
      end

      # @rbs (Hash[Symbol, runtime_value] tables) -> void
      def cache_generated_action_contracts!(tables)
        shareable = defined?(Ractor) && Ractor.respond_to?(:shareable?) && Ractor.shareable?(tables)
        return unless shareable
        return unless generated_action_contract_cache_accessible?

        self.class.instance_variable_set(:@__ibex_validated_parser_tables, tables)
      rescue FrozenError
        nil
      end

      # Ruby 3.0-3.3 expose the main Ractor as an object instead of exposing
      # Ractor.main?. Class instance variables cannot be read or written from
      # another Ractor on those versions.
      # @rbs () -> bool
      def generated_action_contract_cache_accessible?
        return true unless Object.const_defined?(:Ractor, false)

        ractor = Object.const_get(:Ractor)
        return ractor.__send__(:main?) if ractor.respond_to?(:main?)
        return ractor.__send__(:current).equal?(ractor.__send__(:main)) if
          ractor.respond_to?(:current) && ractor.respond_to?(:main)

        true
      end

      # @rbs (Hash[Symbol, runtime_value] tables) -> void
      def validate_generated_action_contracts!(tables)
        tables.fetch(:productions).each_with_index do |production, index|
          validate_composition_action_contract!(production, index)
          validate_values_action_contract!(production, index)
          validate_positional_action_contract!(production, index)
        end
      end

      # @rbs (Hash[Symbol, runtime_value] production, Integer index) -> void
      def validate_composition_action_contract!(production, index)
        return unless production[:composition_action] == true
        return if production[:location_action] == true && generated_action_symbol?(production[:action])

        raise ParseError,
              "(tables):1:1: parser table format version #{PARSER_TABLE_FORMAT_VERSION} " \
              "production #{index} has an inconsistent " \
              ":composition_action marker; a generated action Symbol with :location_action is required"
      end

      # @rbs (Hash[Symbol, runtime_value] production, Integer index) -> void
      def validate_values_action_contract!(production, index)
        borrowed = production[:borrowed_values_action] == true
        if borrowed && production[:values_action] != true
          raise ParseError,
                "(tables):1:1: parser table format version #{PARSER_TABLE_FORMAT_VERSION} " \
                "production #{index} has an inconsistent " \
                ":borrowed_values_action marker; :values_action is required"
        end
        return if production[:values_action] != true
        return if generated_action_symbol?(production[:action]) &&
                  production[:location_action] != true &&
                  production[:composition_action] != true &&
                  production.fetch(:location_context_length, 0).zero?

        raise ParseError,
              "(tables):1:1: parser table format version #{PARSER_TABLE_FORMAT_VERSION} " \
              "production #{index} has an inconsistent " \
              ":values_action marker; a generated action Symbol without location, composition, or context " \
              "markers is required"
      end

      # @rbs (Hash[Symbol, runtime_value] production, Integer index) -> void
      def validate_positional_action_contract!(production, index)
        return unless production[:positional_action] == true

        return if positional_action_contract?(production)

        raise ParseError,
              "(tables):1:1: parser table format version #{PARSER_TABLE_FORMAT_VERSION} " \
              "production #{index} has an inconsistent " \
              ":positional_action marker; a generated action Symbol with zero to four RHS values and no other " \
              "action ABI markers is required"
      end

      # @rbs (Hash[Symbol, runtime_value] production) -> bool
      def positional_action_contract?(production)
        production[:length].is_a?(Integer) &&
          production[:length].between?(0, 4) &&
          generated_action_symbol?(production[:action]) &&
          production[:values_action] != true &&
          production[:borrowed_values_action] != true &&
          production[:location_action] != true &&
          production[:composition_action] != true &&
          production.fetch(:location_context_length, 0).zero?
      end

      # @rbs () -> runtime_value
      def action_for_current_state
        tables = parser_tables
        eager = tables.fetch(:eager_reductions, EMPTY_ROW)[@state_stack.last]
        while @lookahead.equal?(NO_LOOKAHEAD)
          return eager if eager

          read_lookahead
        end
        return SYNC_RECOVER_ACTION if sync_recovery_active?
        return eager if eager
        return action_for_current_state if @syntax_only && replace_lookahead_with_subtree?
        return ERROR_ACTION unless tables.fetch(:token_names).key?(@lookahead)

        state = @state_stack.last
        table_lookup(tables.fetch(:actions), state, @lookahead) || default_action(state) || ERROR_ACTION
      end

      # @rbs (runtime_value action) -> runtime_value
      def perform(action)
        case action.first
        when :shift
          next_state = action.fetch(1)
          @runtime_fast_path ? fast_shift(next_state) : shift(next_state)
        when :reduce
          production_id = action.fetch(1)
          if @runtime_fast_path
            production = parser_tables.fetch(:productions).fetch(production_id)
            length = production.fetch(:length)
            return fast_reduce(production_id, production, length) if fast_reduction_eligible?(production, length)
          end

          reduce(production_id, production)
        when :accept
          result = finalize_cst(@value_stack.last)
          emit_accept_event(EventSanitizer.value(result), "table") if @runtime_observers
          [:accepted, result]
        when :error
          materialize_lookahead_token_display!
          recover
        when :sync_recover
          materialize_lookahead_token_display!
          continue_sync_recovery
        else raise ParseError, "(tables):1:1: unknown parser action #{action.inspect}"
        end
      end

      # @rbs (Integer next_state) -> [:continue]
      def fast_shift(next_state)
        value = @lookahead_value
        ensure_stack_capacity!
        @state_stack << next_state
        @value_stack << value
        @lookahead = NO_LOOKAHEAD
        @lookahead_location = nil
        @runtime_lookahead_token_display = nil
        @recovery_shifts -= 1 if @recovery_shifts.positive?
        CONTINUE_OUTCOME
      end

      # @rbs (Hash[Symbol, runtime_value] production, runtime_value length) -> bool
      def fast_reduction_eligible?(production, length)
        action = production[:action]
        return false if action && !generated_values_action?(production, action)

        length.is_a?(Integer) && !length.negative? &&
          length <= @value_stack.length && length < @state_stack.length
      end

      # @rbs (Integer production_id, Hash[Symbol, runtime_value] production, Integer length) -> [:continue]
      def fast_reduce(production_id, production, length)
        action = production[:action]
        return fast_values_reduce(production_id, production, length, action) if action

        result = length.zero? ? nil : @value_stack.fetch(@value_stack.length - length)
        remaining = length
        while remaining.positive?
          @state_stack.pop
          @value_stack.pop
          remaining -= 1
        end
        next_state = table_lookup(parser_tables.fetch(:gotos), @state_stack.last, production.fetch(:lhs))
        raise ParseError, "(tables):1:1: missing goto for production #{production_id}" if next_state.nil?

        ensure_stack_capacity!
        @state_stack << next_state
        @value_stack << result
        CONTINUE_OUTCOME
      end

      # @rbs (Integer production_id, Hash[Symbol, runtime_value] production, Integer length,
      #   Symbol action) -> runtime_value
      def fast_values_reduce(production_id, production, length, action)
        hook_values = @value_stack.last(length)
        values = hook_values.dup
        remaining = length
        while remaining.positive?
          @state_stack.pop
          @value_stack.pop
          remaining -= 1
        end
        result = values_reduction_value(production, action, values, production_id, nil)
        refresh_runtime_fast_path_after_user_code!
        next_state = table_lookup(parser_tables.fetch(:gotos), @state_stack.last, production.fetch(:lhs))
        raise ParseError, "(tables):1:1: missing goto for production #{production_id}" if next_state.nil?

        ensure_stack_capacity!
        push_reduction_result(next_state, result, nil)
        trace_reduction(production_id, length, production.fetch(:lhs), result, next_state)
        unless @runtime_fast_path
          lookup = Object.instance_method(:method)
          unless runtime_method_unchanged?(lookup, :on_reduce, :__ibex_fast_path_on_reduce)
            on_reduce(production_id, hook_values, result)
          end
          unless runtime_method_unchanged?(lookup, :on_reduce_location, :__ibex_fast_path_on_reduce_location)
            on_reduce_location(production_id, hook_values, result, Array.new(length), nil)
          end
        end
        return accept_reduction(result) if @accept_requested
        return recover(report: false) if @semantic_error

        CONTINUE_OUTCOME
      end

      # @rbs (Integer next_state) -> runtime_value
      def shift(next_state)
        token_id = @lookahead
        value = @lookahead_value
        location = @lookahead_location
        from_state = @state_stack.last
        token_display = token_to_str(token_id)
        trace("shift #{token_display}#{trace_value_suffix(value, token_id)} -> state #{next_state}") if @yydebug
        event_observers = @runtime_step_observers&.values
        event_data = if event_observers
                       runtime_token_data(
                         token_id: token_id,
                         token_display: token_display,
                         value: value,
                         location: location,
                         state: next_state
                       ).merge("from_state" => @state_stack.last).freeze
                     end
        ensure_stack_capacity!
        @state_stack << next_state
        push_location(location)
        @value_stack << value
        shift_green_token(token_id, value, location, from_state) if @green_builder
        @lookahead = NO_LOOKAHEAD
        @lookahead_location = nil
        @runtime_lookahead_token_display = nil
        @recovery_shifts -= 1 if @recovery_shifts.positive?
        on_shift(token_id, value, next_state)
        on_shift_location(token_id, value, next_state, location)
        emit_runtime_event(:shift, event_data, observers: event_observers) if event_data
        CONTINUE_OUTCOME
      end

      # @rbs (Integer production_id, ?Hash[Symbol, runtime_value]? prefetched_production) -> runtime_value
      def reduce(production_id, prefetched_production = nil) # rubocop:disable Metrics -- allocation-free hot path.
        tables = parser_tables
        production = prefetched_production || tables.fetch(:productions).fetch(production_id)
        length = production.fetch(:length)
        event_observers = @runtime_step_observers&.values
        pre_state = @state_stack.last if event_observers
        values = @value_stack.last(length)
        locations = pop_reduction_locations(length)
        hook_values = production[:positional_action] == true ? values : values.dup
        # Array#last above preserves the native negative-length exception before either stack mutates.
        if length.is_a?(Integer) && !length.negative? &&
           length <= @value_stack.length && length < @state_stack.length
          remaining = length
          while remaining.positive?
            @state_stack.pop
            @value_stack.pop
            remaining -= 1
          end
        else
          @state_stack.pop(length)
          @value_stack.pop(length)
        end
        post_state = @state_stack.last if event_observers
        location = LocationSpan.for_reduction(locations, lookahead: @lookahead_location)
        result = reduction_value(production_id, production, values, locations, location)
        refresh_runtime_fast_path_after_user_code!
        reduce_green(production_id, production, length, @state_stack.last) if @green_builder
        next_state = table_lookup(tables.fetch(:gotos), @state_stack.last, production.fetch(:lhs))
        raise ParseError, "(tables):1:1: missing goto for production #{production_id}" if next_state.nil?

        ensure_stack_capacity!
        push_reduction_result(next_state, result, location)
        trace_reduction(production_id, length, production.fetch(:lhs), result, next_state) if @yydebug
        if event_observers
          event_data = build_reduce_event_data(
            event_observers, production_id, production, length, pre_state, post_state, next_state, result, location
          )
        end
        on_reduce(production_id, hook_values, result)
        on_reduce_location(production_id, hook_values, result, locations, location)
        emit_runtime_event(:reduce, event_data, observers: event_observers) if event_data
        return accept_reduction(result) if @accept_requested
        return recover(report: false) if @semantic_error

        CONTINUE_OUTCOME
      end

      # @rbs (Integer next_state, runtime_value result, runtime_value location) -> void
      def push_reduction_result(next_state, result, location)
        @state_stack << next_state
        push_location(location)
        @value_stack << result
      end

      # @rbs (Integer production_id, Integer length, Integer lhs, runtime_value result, Integer next_state) -> void
      def trace_reduction(production_id, length, lhs, result, next_state)
        return unless @yydebug

        trace("reduce #{production_id} (#{length})#{trace_value_suffix(result, lhs)} -> state #{next_state}")
      end

      # @rbs (Array[Proc]? observers, Integer production_id, Hash[Symbol, runtime_value] production, Integer length,
      #   Integer? pre_state, Integer? post_state, Integer next_state, runtime_value result,
      #   LocationSpan? location) -> Hash[String, runtime_value]?
      def build_reduce_event_data(
        observers, production_id, production, length, pre_state, post_state, next_state, result, location
      )
        return unless observers

        runtime_reduce_data(
          production_id, production, length, pre_state, post_state, next_state, result, location
        )
      end

      # @rbs (Integer production_id, Hash[Symbol, runtime_value] production, Integer length,
      #   Integer? pre_state, Integer? post_state, Integer next_state, runtime_value result,
      #   LocationSpan? location) -> Hash[String, runtime_value]
      def runtime_reduce_data(production_id, production, length, pre_state, post_state, next_state, result, location)
        {
          "production_id" => production_id,
          "lhs" => production.fetch(:lhs),
          "rhs_length" => length,
          "pre_state" => pre_state,
          "post_state" => post_state,
          "goto_state" => next_state,
          "result" => EventSanitizer.value(result),
          "location" => EventSanitizer.location(location)
        }.freeze
      end

      # @rbs (runtime_value result) -> [:accepted, runtime_value]
      def accept_reduction(result)
        result = finalize_cst(result)
        emit_accept_event(EventSanitizer.value(result), "semantic") if @runtime_observers
        [:accepted, result]
      end

      # @rbs (Integer production_id, Hash[Symbol, runtime_value] production, Array[runtime_value] values,
      #   Array[runtime_value] locations, LocationSpan? location) -> runtime_value
      def reduction_value(production_id, production, values, locations, location) # rubocop:disable Metrics -- explicit hot path.
        previous_locations = @semantic_locations
        previous_names = @semantic_location_names
        previous_result_location = @semantic_result_location
        return values.first if @syntax_only

        action = production[:action]
        return actionless_reduction_value(production_id, production, values, locations, location) unless action

        context_length = production.fetch(:location_context_length, 0)
        action_locations = if context_length.positive?
                             (@location_stack || []).last(context_length)
                           else
                             locations
                           end
        @semantic_locations = action_locations
        @semantic_location_names = production.fetch(:location_names, EMPTY_LOCATION_NAMES)
        @semantic_result_location = location
        return __send__(action, *values) if generated_positional_action?(production, action)
        return __send__(action, values) if generated_values_action?(production, action)

        value_stack = @value_stack.dup
        callable = action.respond_to?(:call)
        if generated_location_action?(production, action)
          location_stack = (@location_stack || []).dup
          if generated_composition_action?(production, action)
            if callable
              return instance_exec(
                values, value_stack, locations, location_stack, location, @lookahead_location, &action
              )
            end

            return __send__(action, values, value_stack, locations, location_stack, location, @lookahead_location)
          end

          return instance_exec(values, value_stack, locations, location_stack, location, &action) if callable

          return __send__(action, values, value_stack, locations, location_stack, location)
        end

        callable ? instance_exec(values, value_stack, &action) : __send__(action, values, value_stack)
      ensure
        @semantic_locations = previous_locations
        @semantic_location_names = previous_names
        @semantic_result_location = previous_result_location
      end

      # @rbs (Hash[Symbol, runtime_value] production, Symbol action, Array[runtime_value] values,
      #   Array[runtime_value] | Integer locations, LocationSpan? location) -> runtime_value
      def values_reduction_value(production, action, values, locations, location)
        previous_locations = @semantic_locations
        previous_names = @semantic_location_names
        previous_result_location = @semantic_result_location
        @semantic_locations = locations
        @semantic_location_names = production.fetch(:location_names, EMPTY_LOCATION_NAMES)
        @semantic_result_location = location
        __send__(action, values)
      ensure
        @semantic_locations = previous_locations
        @semantic_location_names = previous_names
        @semantic_result_location = previous_result_location
      end

      # @rbs (Integer production_id, Hash[Symbol, runtime_value] production, Array[runtime_value] values,
      #   Array[runtime_value] locations, LocationSpan? location) -> runtime_value
      def actionless_reduction_value(_production_id, _production, values, _locations, _location)
        values.first
      end

      # @rbs (Hash[Symbol, runtime_value] production, runtime_value action) -> bool
      def generated_location_action?(production, action)
        production[:location_action] == true &&
          generated_action_symbol?(action)
      end

      # @rbs (Hash[Symbol, runtime_value] production, runtime_value action) -> bool
      def generated_values_action?(production, action)
        production[:values_action] == true &&
          generated_action_symbol?(action)
      end

      # @rbs (Hash[Symbol, runtime_value] production, runtime_value action) -> bool
      def generated_positional_action?(production, action)
        production[:positional_action] == true &&
          generated_action_symbol?(action)
      end

      # @rbs (Hash[Symbol, runtime_value] production, runtime_value action) -> bool
      def generated_composition_action?(production, action)
        production[:composition_action] == true &&
          generated_location_action?(production, action)
      end

      # @rbs (runtime_value action) -> bool
      def generated_action_symbol?(action)
        action.is_a?(Symbol) && action.name.match?(GENERATED_ACTION_NAME)
      end

      # @rbs () -> bool
      def cst_enabled?
        parser_tables[:cst].is_a?(Hash)
      end

      # @rbs (Integer token_id, runtime_value value, runtime_value location, Symbol reason) -> void
      def capture_cst_error(token_id, value, location, reason)
        return unless cst_enabled?

        @syntax_diagnostics << {
          token_id: token_id, value: value, location: location, reason: reason
        }.freeze
      end

      # @rbs (runtime_value value) -> runtime_value
      def finalize_cst(value)
        return value unless cst_enabled?

        finalize_red_green_cst(value)
      end

      # @rbs () -> nil
      def failed_cst
        finalize_failed_green_cst
        nil
      end

      # @rbs (ParseError error) -> nil
      def cst_lexical_failure(error)
        @syntax_diagnostics << error
        finalize_lexical_green_cst(error)
        nil
      end

      # @rbs (runtime_value location, Symbol key) -> runtime_value
      def cst_location_value(location, key)
        if location.is_a?(Hash)
          value = location[key]
          return value if value || location.key?(key)
          return if location.key?(:ibex_lexer_start_state)

          return location[key.name]
        end
        return location.public_send(key) if location.respond_to?(key)

        nil
      end

      # @rbs (Hash[Symbol, runtime_value] tables) -> void
      def prepare_green_cst(tables) # rubocop:disable Metrics/MethodLength
        @syntax_root = nil
        @syntax_parse_memo = nil
        config = tables[:cst]
        unless config.is_a?(Hash)
          @green_builder = nil
          @green_kinds = nil
          @green_cache = nil
          @syntax_diagnostics = EMPTY_LOCATIONS
          @green_pending_skipped = EMPTY_GREEN_TRIVIA
          @green_token_states = EMPTY_LOCATIONS
          @green_memo_stack = EMPTY_LOCATIONS
          return
        end

        require_relative "cst" unless defined?(Ibex::Runtime::CST::Kind)

        @syntax_diagnostics = [] if @syntax_diagnostics.frozen?
        @green_pending_skipped = [] if @green_pending_skipped.frozen?
        @green_token_states = [] if @green_token_states.frozen?
        @green_memo_stack = [] if @green_memo_stack.frozen?
        @syntax_diagnostics.clear
        @green_pending_skipped.clear
        kinds = tables[:cst_kinds]
        kinds = CST::Kind.new(config.fetch(:kinds), slots: config.fetch(:slots)) unless kinds.is_a?(CST::Kind)
        cache = @green_cache_override || CST::NodeCache.new
        @green_kinds = kinds
        @green_cache = cache
        @green_token_states.clear
        @green_memo_stack.clear
        @green_parse_memo_valid = true
        @green_initial_state = @state_stack.first || 0
        @green_reused_right_edge = false
        @incremental_reused_descendants = 0
        @green_builder = CST::GreenBuilder.new(kinds: kinds, cache: cache)
      end

      # @rbs (Hash[Symbol, runtime_value] tables) -> void
      def reset_cst_results(tables)
        prepare_green_cst(tables)
      end

      # rubocop:disable Metrics/PerceivedComplexity -- generated locations have a deliberate allocation-free path.
      # @rbs (Integer token_id, runtime_value value, runtime_value location, Integer from_state) -> void
      def shift_green_token(token_id, value, location, from_state)
        builder = @green_builder
        kinds = @green_kinds
        return unless builder && kinds

        if location.is_a?(Hash) && location.key?(:ibex_lexer_start_state)
          trailing = location[:cst_previous_trailing] || EMPTY_GREEN_TRIVIA
          location_leading = location[:leading_trivia] || EMPTY_GREEN_TRIVIA
          repair = location[:ibex_repair]
          token_text = location[:ibex_cst_text]
          token_text = value unless token_text.is_a?(String)
          token_text = "" unless token_text.is_a?(String)
          lexer_state = location[:ibex_lexer_start_state]
          lexer_state = lexer_state ? lexer_state.to_sym : :INITIAL
        else
          trailing = green_location_trivia(location, :cst_previous_trailing)
          location_leading = green_location_trivia(location, :leading_trivia)
          repair = cst_location_value(location, :ibex_repair)
          token_text = green_token_text(value, location)
          lexer_state = green_lexer_state(location)
        end

        commit_green_token_shift(
          builder, kinds, token_id, from_state, trailing, location_leading, repair, token_text, lexer_state
        )
      end
      # rubocop:enable Metrics/PerceivedComplexity

      # @rbs (CST::GreenBuilder builder, CST::Kind kinds, Integer token_id, Integer from_state,
      #   Array[CST::GreenTrivia] trailing, Array[CST::GreenTrivia] location_leading, runtime_value repair,
      #   String token_text, Symbol lexer_state) -> void
      def commit_green_token_shift(
        builder, kinds, token_id, from_state, trailing, location_leading, repair, token_text, lexer_state
      )
        if repair == :insert
          builder.missing(token_id)
          @green_token_states << lexer_state
          @green_memo_stack << CST::ParseMemo::Entry.new(from_state)
          return
        end

        attach_green_trailing(builder, trailing) unless trailing.empty?
        if @green_pending_skipped.empty?
          leading = location_leading
          flags = 0
        else
          leading = @green_pending_skipped + location_leading
          @green_pending_skipped.clear
          flags = CST::Flags::CONTAINS_SKIPPED | CST::Flags::CONTAINS_ERROR
        end
        flags |= CST::Flags::CONTAINS_ERROR if repair == :replace || token_id == ERROR_TOKEN
        kind = token_id.negative? ? kinds.fetch(:lexical_error_token) : token_id
        builder.token(kind, token_text, leading: leading, flags: flags)
        @green_token_states << lexer_state
        @green_memo_stack << CST::ParseMemo::Entry.new(from_state)
        @green_reused_right_edge = false
      end

      # Keep trivia in source order: after discarded input, or else on the last token.
      # @rbs (CST::GreenBuilder builder, Array[CST::GreenTrivia] trailing) -> void
      def attach_green_trailing(builder, trailing)
        return if trailing.empty? || @green_reused_right_edge
        return if @green_pending_skipped.empty? && builder.append_trailing_to_last_token(trailing)

        @green_pending_skipped.concat(trailing)
      end

      # @rbs (Integer production_id, Hash[Symbol, runtime_value] production, Integer length, Integer left_state) -> void
      def reduce_green(production_id, production, length, left_state)
        builder = @green_builder
        return unless builder

        config = parser_tables.fetch(:cst)
        slot = config.fetch(:slots).fetch(production_id, nil)
        kind = slot ? slot.fetch(:node_kind) : production.fetch(:lhs)
        flags = length.zero? ? CST::Flags::SYNTHETIC : 0
        builder.node(kind, length, flags: flags)
        entry = if length.zero?
                  CST::ParseMemo::Entry.new(left_state)
                else
                  CST::ParseMemo::Entry.new(left_state, children: @green_memo_stack.pop(length).freeze)
                end
        @green_memo_stack << entry
      end

      # @rbs (runtime_value value, runtime_value location) -> String
      def green_token_text(value, location)
        text = if location.is_a?(Hash) && location.key?(:ibex_lexer_start_state)
                 location[:ibex_cst_text]
               else
                 cst_location_value(location, :ibex_cst_text)
               end
        return text if text.is_a?(String)
        return value if value.is_a?(String)

        ""
      end

      # @rbs (runtime_value location, Symbol key) -> Array[CST::GreenTrivia]
      def green_location_trivia(location, key)
        trivia = if location.is_a?(Hash) && location.key?(:ibex_lexer_start_state)
                   location[key]
                 else
                   cst_location_value(location, key)
                 end
        return EMPTY_GREEN_TRIVIA unless trivia.is_a?(Array)
        return trivia if trivia.frozen?
        return trivia if trivia.all?(CST::GreenTrivia)

        trivia.grep(CST::GreenTrivia)
      end

      # @rbs (runtime_value value) -> runtime_value
      def finalize_red_green_cst(value)
        builder = @green_builder || raise(ParseError, "(cst):1:1: Green builder is unavailable")
        kinds = @green_kinds || raise(ParseError, "(cst):1:1: kind metadata is unavailable")
        incomplete = @lookahead != EOF_TOKEN
        unless incomplete
          attach_green_trailing(builder, green_location_trivia(@lookahead_location, :cst_previous_trailing))
        end
        empty_trivia = [] #: Array[CST::GreenTrivia]
        eof_leading = incomplete ? empty_trivia : green_location_trivia(@lookahead_location, :leading_trivia)
        if @green_pending_skipped.empty?
          leading = eof_leading
          flags = 0
        else
          leading = @green_pending_skipped + eof_leading
          @green_pending_skipped.clear
          flags = CST::Flags::CONTAINS_SKIPPED | CST::Flags::CONTAINS_ERROR
        end
        eof = builder.make_token(EOF_TOKEN, "", leading: leading, flags: flags)
        @green_token_states << green_lexer_state(@lookahead_location)
        green = if builder.size == 1
                  builder.finish_source_file(eof, incomplete: incomplete)
                else
                  builder.finish_synthetic_root([eof], incomplete: incomplete)
                end
        install_syntax_root(green, kinds)
        install_parse_memo(green)
        value
      end

      # @rbs () -> void
      def finalize_failed_green_cst
        builder = @green_builder || raise(ParseError, "(cst):1:1: Green builder is unavailable")
        kinds = @green_kinds || raise(ParseError, "(cst):1:1: kind metadata is unavailable")
        trailing = [] #: Array[CST::GreenNode | CST::GreenToken]
        attach_green_trailing(builder, green_location_trivia(@lookahead_location, :cst_previous_trailing))
        leading = @green_pending_skipped + green_location_trivia(@lookahead_location, :leading_trivia)
        @green_pending_skipped.clear
        if @lookahead.equal?(NO_LOOKAHEAD)
          trailing << builder.make_token(EOF_TOKEN, "", leading: leading) unless leading.empty?
        elsif @lookahead == EOF_TOKEN
          trailing << builder.make_token(EOF_TOKEN, "", leading: leading)
        else
          kind = @lookahead.is_a?(Integer) && @lookahead >= 0 ? @lookahead : kinds.fetch(:lexical_error_token)
          trailing << builder.make_token(
            kind, green_token_text(@lookahead_value, @lookahead_location),
            leading: leading,
            flags: CST::Flags::CONTAINS_ERROR
          )
        end
        install_syntax_root(builder.finish_synthetic_root(trailing), kinds)
      end

      # @rbs (ParseError error) -> void
      def finalize_lexical_green_cst(error)
        builder = @green_builder || raise(ParseError, "(cst):1:1: Green builder is unavailable")
        kinds = @green_kinds || raise(ParseError, "(cst):1:1: kind metadata is unavailable")
        at_lookahead = !@lookahead.equal?(NO_LOOKAHEAD) && @lookahead_location.equal?(error.location)
        retain_buffered_green_inputs
        leading = @green_pending_skipped + pending_green_trivia
        leading += green_location_trivia(error.location, :leading_trivia) unless at_lookahead
        token = builder.make_token(
          kinds.fetch(:lexical_error_token), at_lookahead ? "" : green_lexical_error_text(error),
          leading: leading, flags: CST::Flags::CONTAINS_ERROR
        )
        @green_pending_skipped.clear
        file = cst_location_value(error.location, :file)
        install_syntax_root(
          builder.finish_synthetic_root([token]), kinds,
          file: file.is_a?(String) ? file : nil
        )
      end

      # @rbs (ParseError error) -> String
      def green_lexical_error_text(error)
        unmatched_text = cst_location_value(error.location, :ibex_cst_unmatched_text)
        unmatched_text.is_a?(String) ? unmatched_text : error.token_value.to_s
      end

      # Keep the tokens that were read but not shifted before parsing stopped.
      # @rbs () -> void
      def retain_buffered_green_inputs
        inputs = @repair_input_buffer || [] #: Array[RepairInput]
        inputs = [current_repair_input] + inputs unless @lookahead.equal?(NO_LOOKAHEAD)
        inputs.each do |input|
          input.deleted.each { |deleted| preserve_deleted_repair_input(deleted) }
          shift_green_token(input.token_id, input.value, input.location, @state_stack.last)
        end
      end

      # @rbs () -> Array[CST::GreenTrivia]
      def pending_green_trivia
        return [] unless respond_to?(:take_cst_pending_green_trivia, true)

        __send__(:take_cst_pending_green_trivia)
      end

      # @rbs (CST::GreenNode green, CST::Kind kinds, ?file: String?) -> void
      def install_syntax_root(green, kinds, file: nil)
        config = parser_tables.fetch(:cst)
        policy = config.fetch(:trivia_policy)
        location_file = cst_location_value(@lookahead_location, :file)
        source_file = file || (location_file if location_file.is_a?(String))
        source = CST::SourceText.new(green.to_source.freeze, file: source_file)
        @syntax_root = CST::SyntaxNode.new(
          green: green, kinds: kinds, trivia_policy: policy, source_text: source
        )
        emit_incremental_event(
          :cst_built,
          {
            "descendant_count" => green.descendant_count,
            "full_width" => green.full_width,
            "contains_error" => green.flags.anybits?(CST::Flags::CONTAINS_ERROR)
          }
        )
      end

      # @rbs (runtime_value value) -> CST::ParseResult
      def syntax_parse_result(value)
        root = @syntax_root
        raise ParseError, "(cst):1:1: parse_with_syntax requires a format-v6 CST parser" unless root

        CST::ParseResult.new(value: value, syntax_root: root, diagnostics: @syntax_diagnostics)
      end

      # @rbs () -> Array[Symbol]
      def syntax_token_states
        @green_token_states.dup.freeze
      end

      # @rbs (CST::GreenNode green) -> void
      def install_parse_memo(green)
        return unless @green_parse_memo_valid && @green_memo_stack.one?

        states = [@green_initial_state] #: Array[Integer?]
        @green_memo_stack.fetch(0).append_to(states)
        states << @state_stack.last
        return unless states.length == green.descendant_count

        @syntax_parse_memo = CST::ParseMemo.new(
          left_states: states,
          grammar_digest: parser_tables.fetch(:grammar_digest),
          state_count: parser_tables.fetch(:state_count),
          production_count: parser_tables.fetch(:production_count)
        )
      end

      # @rbs (runtime_value location) -> Symbol
      def green_lexer_state(location)
        state = if location.is_a?(Hash) && location.key?(:ibex_lexer_start_state)
                  location[:ibex_lexer_start_state]
                else
                  cst_location_value(location, :ibex_lexer_start_state)
                end
        state ? state.to_sym : :INITIAL
      end

      # @rbs (CST::NodeCache cache) { () -> runtime_value } -> runtime_value
      def with_syntax_only(cache)
        previous_mode = @syntax_only
        previous_cache = @green_cache_override
        @syntax_only = true
        @green_cache_override = cache
        @runtime_fast_path = false
        yield
      ensure
        @syntax_only = previous_mode
        @green_cache_override = previous_cache
      end

      # @rbs (runtime_value source, CST::NodeCache cache) -> CST::SyntaxResult
      def parse_syntax_token_source(source, cache)
        with_syntax_only(cache) do
          value = drive_parser(source)
          parsed = syntax_parse_result(value)
          CST::SyntaxResult.new(
            syntax_root: parsed.syntax_root,
            diagnostics: parsed.diagnostics,
            reused_ratio: 0.0
          )
        end
      end

      # @rbs (CST::ReusableSubtree subtree) -> void
      def push_reusable_green_subtree(subtree)
        unless @syntax_only && @state_stack.last == subtree.left_state
          raise ParseError, "(incremental):1:1: reusable subtree state mismatch"
        end

        builder = @green_builder || raise(ParseError, "(incremental):1:1: Green builder is unavailable")
        builder.append_trailing_to_last_token(subtree.previous_trailing) unless @green_reused_right_edge
        next_state = table_lookup(parser_tables.fetch(:gotos), @state_stack.last, subtree.lhs)
        raise ParseError, "(incremental):1:1: reusable subtree has no goto" unless next_state

        ensure_stack_capacity!
        @state_stack << next_state
        push_location(nil)
        @value_stack << nil
        builder.subtree(subtree.green)
        @green_memo_stack << CST::ParseMemo::Entry.new(nil, segment: subtree.left_states)
        @green_reused_right_edge = true
        @incremental_reused_descendants += subtree.green.descendant_count
      end

      # A subtree can start in a state that the parser enters after it read the first token of the subtree.
      # @rbs () -> bool
      def replace_lookahead_with_subtree?
        source = @runtime_source
        return false unless source.respond_to?(:subtree_from_last_token) && !@recovery_shifts.positive?

        subtree = source.subtree_from_last_token(@state_stack.last)
        return false unless subtree

        @lookahead = NO_LOOKAHEAD
        @lookahead_value = nil
        @lookahead_location = nil
        @runtime_lookahead_token_display = nil
        push_reusable_green_subtree(subtree)
        true
      end

      # @rbs (Symbol type, Hash[runtime_value, runtime_value] data) -> void
      def emit_incremental_event(type, data)
        emit_runtime_event(type, data) if @runtime_observers
      end

      # @rbs () -> void
      def discard_green_lookahead
        @green_parse_memo_valid = false
        builder = @green_builder
        kinds = @green_kinds
        return unless builder && kinds

        attach_green_trailing(builder, green_location_trivia(@lookahead_location, :cst_previous_trailing))
        @green_reused_right_edge = false
        kind = @lookahead.is_a?(Integer) && @lookahead >= 0 ? @lookahead : kinds.fetch(:lexical_error_token)
        token = builder.make_token(
          kind, green_token_text(@lookahead_value, @lookahead_location),
          leading: green_location_trivia(@lookahead_location, :leading_trivia),
          flags: CST::Flags::CONTAINS_ERROR
        )
        return if @green_pending_skipped.empty? && builder.append_to_last_error(token)

        @green_pending_skipped << CST::GreenTrivia.new(
          kind: kinds.fetch(:skipped_tokens), text: token.to_source
        )
      end

      # Synchronization removed states, so the input of their elements was skipped before the synchronization token.
      # @rbs () -> void
      def discard_green_elements
        builder = @green_builder
        kinds = @green_kinds
        return unless builder && kinds

        count = builder.size - @state_stack.length + 1
        @green_memo_stack.pop(count)
        skipped = builder.pop(count).reject { |element| element.full_width.zero? }.map do |element|
          CST::GreenTrivia.new(kind: kinds.fetch(:skipped_tokens), text: element.to_source)
        end
        @green_pending_skipped.unshift(*skipped)
      end

      # @rbs (?report: bool) -> runtime_value
      def recover(report: true)
        @runtime_fast_path = false
        materialize_lookahead_token_display! unless @lookahead.equal?(NO_LOOKAHEAD)
        @semantic_error = false
        reduction = recovery_reduction if report && @recovery_shifts.positive?
        return perform(reduction) if reduction
        return resume_recovery if @recovery_shifts == RECOVERY_SHIFTS
        return reenter_recovery if @recovery_shifts.positive?

        begin_recovery(report)
      end

      # The reduction that racc runs before it discards a token or a stack entry.
      # @rbs () -> [:reduce, Integer]?
      def recovery_reduction
        return if @lookahead.equal?(NO_LOOKAHEAD)

        production, rejected = parser_tables.fetch(:recovery_reductions, EMPTY_ROW)[@state_stack.last]
        [:reduce, production] if production && !rejected.include?(@lookahead)
      end

      # No token was shifted since the synthetic `error`: discard the offending
      # token and shift `error` again so its value is the last discarded one.
      # @rbs () -> runtime_value
      def resume_recovery
        return CONTINUE_OUTCOME if @lookahead.equal?(NO_LOOKAHEAD)

        outcome = continue_recovery
        return outcome if outcome.first == :done || cst_enabled? || sync_recovery_configured?
        return outcome if shift_error_token(@recovery_location)

        emit_reject_event("no_recovery_state", runtime_current_token_data) if @runtime_observers
        [:done, nil]
      end

      # A token was shifted since the last recovery, so the offending token may
      # itself synchronize: keep it and recover without another report.
      # @rbs () -> runtime_value
      def reenter_recovery
        consume_recovery_attempt!
        fallback_recovery(recovery_context(true), nil, @runtime_observers && runtime_observer_snapshot)
      end

      # @rbs () -> runtime_value
      def continue_recovery
        return reject_recovery_eof if @lookahead == EOF_TOKEN

        token_display = token_to_str(@lookahead)
        event_observers = runtime_observer_snapshot if @runtime_observers
        event_data = runtime_discard_data(token_display) if event_observers
        trace("discard #{token_display} during recovery") if @yydebug
        on_discard(@lookahead, @lookahead_value, @lookahead_location, :recovery)
        discard_green_lookahead
        @lookahead = NO_LOOKAHEAD
        @lookahead_location = nil
        @runtime_lookahead_token_display = nil
        emit_runtime_event(:discard, event_data, observers: event_observers) if event_data
        CONTINUE_OUTCOME
      end

      # @rbs () -> [:done, nil]
      def reject_recovery_eof
        if @runtime_observers
          observers = runtime_observer_snapshot
          data = runtime_current_token_data
          emit_reject_event("eof_during_recovery", data, observers: observers)
        end
        [:done, cst_enabled? ? failed_cst : nil]
      end

      # @rbs (String token_display) -> Hash[String, runtime_value]
      def runtime_discard_data(token_display)
        runtime_token_data(
          token_id: @lookahead,
          token_display: token_display,
          value: @lookahead_value,
          location: @lookahead_location,
          state: @state_stack.last
        ).merge("reason" => "recovery").freeze
      end

      # @rbs (bool report) -> runtime_value
      def begin_recovery(report)
        consume_recovery_attempt!
        repair = report ? selected_repair : nil
        return REPAIR_PENDING_OUTCOME if repair.equal?(RepairSearch::NEED_INPUT)

        context = recovery_context(report)
        capture_cst_error(context[:token_id], context[:value], context[:location], context[:reason].to_sym)
        token_data, recovery_observers = publish_error_context(context)
        notify_error_handler(context, repair) if report
        return commit_repair(repair) if repair.is_a?(RepairPlan)

        while report && (reduction = recovery_reduction)
          outcome = perform(reduction)
          return outcome unless outcome.equal?(CONTINUE_OUTCOME)
        end
        fallback_recovery(context, token_data, recovery_observers)
      end

      # @rbs (bool report) -> Hash[Symbol, runtime_value]
      def recovery_context(report)
        {
          token_id: @lookahead,
          value: @lookahead_value,
          token_display: @runtime_lookahead_token_display,
          location: @lookahead_location,
          value_stack: @value_stack.dup,
          state: @state_stack.last,
          reason: report ? "syntax" : "semantic"
        }
      end

      # @rbs (Hash[Symbol, runtime_value] context) -> [Hash[String, runtime_value]?, Array[Proc]?]
      def publish_error_context(context)
        error_observers = runtime_observer_snapshot if @runtime_observers
        if error_observers
          token_data = runtime_original_token_data(
            context[:token_id], context[:token_display], context[:value], context[:location], context[:state]
          )
          emit_runtime_event(
            :error, token_data.merge("reason" => context[:reason]), observers: error_observers
          )
        end
        [token_data, (runtime_observer_snapshot if @runtime_observers)]
      end

      # @rbs (Hash[Symbol, runtime_value] context, runtime_value repair) -> void
      def notify_error_handler(context, repair)
        @repair_selected = repair.is_a?(RepairPlan)
        begin
          on_error(context[:token_id], context[:value], context.fetch(:value_stack).dup)
        ensure
          @repair_selected = false
        end
      end

      # @rbs (RepairPlan repair) -> [:continue]
      def commit_repair(repair)
        on_repair(repair)
        apply_repair(repair)
        CONTINUE_OUTCOME
      end

      # @rbs (Hash[Symbol, runtime_value] context, Hash[String, runtime_value]? token_data,
      #   Array[Proc]? recovery_observers) -> runtime_value
      # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
      # Green restoration mirrors the existing state/value/location transactional fallback.
      def fallback_recovery(context, token_data, recovery_observers)
        state_stack = @state_stack.dup if sync_recovery_configured?
        value_stack = @value_stack.dup if state_stack
        location_stack = @location_stack&.dup if state_stack
        green_stack = @green_builder&.snapshot if state_stack
        unless shift_error_token
          if state_stack
            # steep:ignore:start
            install_state_stack(state_stack)
            # steep:ignore:end
            install_value_stack(value_stack || [])
            # steep:ignore:start
            install_location_stack(location_stack)
            # steep:ignore:end
            @green_builder&.restore(green_stack || [])
            return begin_sync_recovery(context, token_data, recovery_observers)
          end

          return reject_without_recovery(
            context[:token_id], context[:token_display], context[:value], context[:location], context[:state],
            token_data, recovery_observers
          )
        end

        @recovery_shifts = RECOVERY_SHIFTS
        @recovery_location = context[:location]
        finish_recovery(
          context[:token_id], context[:token_display], context[:value], context[:location], context[:state],
          context[:value_stack], token_data, context[:reason], recovery_observers
        )
      end
      # rubocop:enable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity

      # @rbs (runtime_value token_id, runtime_value token_display, runtime_value value, runtime_value location,
      #   Integer state) -> Hash[String, runtime_value]
      def runtime_original_token_data(token_id, token_display, value, location, state)
        runtime_token_data(
          token_id: token_id,
          token_display: token_display,
          value: value,
          location: location,
          state: state
        )
      end

      # @rbs (runtime_value token_id, runtime_value token_display, runtime_value value, runtime_value location,
      #   Integer original_state, Hash[String, runtime_value]? token_data,
      #   Array[Proc]? observers) -> [:done, nil]
      def reject_without_recovery(token_id, token_display, value, location, original_state, token_data, observers)
        if observers
          reject_data = token_data || runtime_original_token_data(
            token_id, token_display, value, location, original_state
          )
          emit_reject_event(
            "no_recovery_state",
            reject_data.merge("state" => @state_stack.last),
            observers: observers
          )
        end
        [:done, cst_enabled? ? failed_cst : nil]
      end

      # @rbs (runtime_value token_id, runtime_value token_display, runtime_value value, runtime_value location,
      #   Integer original_state, Array[runtime_value] value_stack, Hash[String, runtime_value]? token_data,
      #   String reason, Array[Proc]? observers) -> [:continue]
      def finish_recovery(
        token_id, token_display, value, location, original_state, value_stack, token_data, reason, observers
      )
        recover_data = if observers
                         token_data || runtime_original_token_data(
                           token_id, token_display, value, location, original_state
                         )
                       end
        on_error_recover(token_id, value, value_stack)
        on_error_recover_location(token_id, value, value_stack, location, @state_stack.last)
        if recover_data
          emit_runtime_event(
            :recover,
            recover_data.merge(
              "from_state" => original_state,
              "state" => @state_stack.last,
              "reason" => reason
            ),
            observers: observers
          )
        end
        CONTINUE_OUTCOME
      end

      # @rbs (token_id: runtime_value, token_display: runtime_value, value: runtime_value,
      #   location: runtime_value, state: Integer) -> Hash[String, runtime_value]
      def runtime_token_data(token_id:, token_display:, value:, location:, state:)
        if token_id.equal?(NO_LOOKAHEAD)
          return {
            "state" => state,
            "token_id" => nil,
            "token" => nil,
            "value" => nil,
            "location" => nil
          }.freeze
        end

        {
          "state" => state,
          "token_id" => token_id,
          "token" => EventSanitizer.value(token_display),
          "value" => EventSanitizer.value(value),
          "location" => EventSanitizer.location(location)
        }.freeze
      end

      # @rbs () -> Hash[String, runtime_value]
      def runtime_current_token_data
        runtime_token_data(
          token_id: @lookahead,
          token_display: @runtime_lookahead_token_display,
          value: @lookahead_value,
          location: @lookahead_location,
          state: @state_stack.last
        )
      end

      # @rbs (runtime_value result_summary, String reason) -> void
      def emit_accept_event(result_summary, reason)
        emit_runtime_event(
          :accept,
          { "state" => @state_stack.last, "result" => result_summary, "reason" => reason }
        )
      end

      # @rbs (String reason, Hash[String, runtime_value] token_data, ?observers: Array[Proc]?) -> void
      def emit_reject_event(reason, token_data, observers: runtime_observer_snapshot)
        emit_runtime_event(
          :reject,
          token_data.merge("reason" => reason),
          observers: observers
        )
      end

      # @rbs (?runtime_value location) -> bool
      def shift_error_token(location = @lookahead_location)
        popped = 0
        @green_parse_memo_valid = false
        loop do
          action = table_lookup(parser_tables.fetch(:actions), @state_stack.last, ERROR_TOKEN)
          if action&.first == :shift
            trace("recover: shift error -> state #{action.fetch(1)}") if @yydebug
            ensure_stack_capacity!
            @state_stack << action.fetch(1)
            push_location(location)
            @value_stack << @lookahead_value
            builder = @green_builder
            if builder
              builder.absorb_into_error(popped)
              empty = [] #: Array[CST::ParseMemo::Entry]
              children = popped.zero? ? empty : @green_memo_stack.pop(popped)
              @green_memo_stack << CST::ParseMemo::Entry.new(@state_stack.last, children: children)
            end
            return true
          end
          return false if @state_stack.length == 1

          trace("recover: pop state #{@state_stack.last}") if @yydebug
          @state_stack.pop
          @value_stack.pop
          @location_stack&.pop
          popped += 1
        end
      end

      # @rbs () -> void
      def ensure_stack_capacity!
        observed = @state_stack.length + 1
        limit = @resource_limits.max_stack_depth
        return if observed <= limit

        raise ResourceLimitError.new(
          resource: :stack_depth, limit: limit, observed: observed,
          state: @state_stack.last, location: @lookahead_location
        )
      end

      # @rbs () -> void
      def consume_recovery_attempt!
        @recovery_attempts += 1
        limit = @resource_limits.max_recovery_attempts
        return if @recovery_attempts <= limit

        raise ResourceLimitError.new(
          resource: :recovery_attempts, limit: limit, observed: @recovery_attempts,
          state: @state_stack.last, location: @lookahead_location
        )
      end

      # @rbs () -> (RepairPlan | Object | nil)
      def selected_repair
        policy = @repair_policy
        return unless policy

        tokens, complete = repair_search_tokens(policy)
        result = RepairSearch.new(parser_tables, policy, tokens, complete: complete).search_result(@state_stack)
        @repair_search_results << result
        return result.plan if result.selected?
        return RepairSearch::NEED_INPUT if result.status == :need_input

        nil
      end

      # @rbs skip
      # steep:ignore Ruby::UndeclaredMethodDefinition
      # steep:ignore:start
      def syntax_repair_search_results
        @repair_search_results.dup.freeze
      end
      # steep:ignore:end

      # @rbs (RepairPolicy policy) -> [Array[RepairInput], bool]
      def repair_search_tokens(policy)
        current = RepairInput.new(
          token_id: @lookahead,
          token_name: @runtime_lookahead_token_display || token_to_str(@lookahead),
          value: @lookahead_value,
          location: @lookahead_location
        )
        buffer = @repair_input_buffer || raise(ParseError, "(repair):1:1: repair input buffer is unavailable")
        while @driver_status == :pull && buffer.length + 1 < policy.max_lookahead &&
              !buffer.last&.eof?
          buffer << repair_input_from_external(read_external_token)
        end
        tokens = ([current] + buffer).take(policy.max_lookahead)
        complete = tokens.any?(&:eof?) || tokens.length >= policy.max_lookahead
        [tokens.freeze, complete]
      end

      # @rbs (RepairPlan plan) -> void
      def apply_repair(plan)
        source = [current_repair_input] + (@repair_input_buffer || [])
        @repair_input_buffer = replay_repair_edits(source, plan.edits)
        clear_repair_lookahead
        @recovery_shifts = 0
        trace("repair cost #{plan.cost}: #{repair_trace(plan)}") if @yydebug
      end

      # @rbs () -> RepairInput
      def current_repair_input
        RepairInput.new(
          token_id: @lookahead,
          token_name: @runtime_lookahead_token_display || token_to_str(@lookahead),
          value: @lookahead_value,
          location: @lookahead_location
        )
      end

      # Snapshot the original buffered prefix before a selected repair is
      # replayed. Syntax tooling consumes locations and token identities only.
      # @rbs skip
      # steep:ignore Ruby::UndeclaredMethodDefinition
      # steep:ignore:start
      def syntax_repair_inputs
        ([current_repair_input] + (@repair_input_buffer || [])).freeze
      end
      # steep:ignore:end

      # @rbs (Array[RepairInput] source, Array[RepairEdit] edits) -> Array[RepairInput]
      def replay_repair_edits(source, edits)
        by_position = edits.group_by(&:position)
        repaired = [] #: Array[RepairInput]
        deleted = [] #: Array[RepairInput]
        source.each_with_index do |input, position|
          position_edits = by_position.fetch(position, [])
          outputs = [] #: Array[RepairInput]
          consumed = append_repair_edits(outputs, input, position_edits)
          outputs << input unless consumed
          deleted += input.deleted + [input] if position_edits.any? { |edit| edit.kind == :delete }
          next if outputs.empty?

          repaired << outputs.first.after_deleted(deleted)
          repaired.concat(outputs.drop(1))
          deleted = []
        end
        deleted.each { |input| preserve_deleted_repair_input(input) }
        by_position.fetch(source.length, []).each do |edit|
          repaired << synthetic_repair_input(edit, value: nil, location: @lookahead_location)
        end
        repaired
      end

      # @rbs (Array[RepairInput] output, RepairInput input, Array[RepairEdit] edits) -> bool
      def append_repair_edits(output, input, edits)
        edits.each do |edit|
          if edit.kind == :insert
            output << synthetic_repair_input(edit, value: nil, location: input.location)
          elsif edit.kind == :replace
            output << synthetic_repair_input(edit, value: input.value, location: input.location)
          end
        end
        edits.any? { |edit| %i[delete replace].include?(edit.kind) }
      end

      # Retain a repair deletion in the concrete tree even though it is absent
      # from the repaired token stream.
      # @rbs (RepairInput input) -> void
      def preserve_deleted_repair_input(input)
        return unless cst_enabled?

        builder = @green_builder
        kinds = @green_kinds
        return unless builder && kinds

        attach_green_trailing(builder, green_location_trivia(input.location, :cst_previous_trailing))
        @green_reused_right_edge = false
        leading = green_location_trivia(input.location, :leading_trivia)
        source = leading.each_with_object(String.new(encoding: Encoding::BINARY)) do |trivia, text|
          text << trivia.text
        end
        source << green_token_text(input.value, input.location)
        @green_pending_skipped << CST::GreenTrivia.new(
          kind: kinds.fetch(:skipped_tokens), text: source
        )
      end

      # @rbs () -> void
      def clear_repair_lookahead
        @lookahead = NO_LOOKAHEAD
        @lookahead_value = nil
        @lookahead_location = nil
        @runtime_lookahead_token_display = nil
      end

      # @rbs (RepairEdit edit, value: runtime_value, location: runtime_value) -> RepairInput
      def synthetic_repair_input(edit, value:, location:)
        location = cst_repair_location(location, edit.kind) if cst_enabled?
        RepairInput.new(token_id: edit.token_id, token_name: edit.token_name, value: value, location: location)
      end

      # @rbs (runtime_value location, Symbol kind) -> Hash[Symbol, runtime_value]
      def cst_repair_location(location, kind)
        return location.merge(ibex_repair: kind).freeze if location.is_a?(Hash)

        {
          file: cst_location_value(location, :file),
          line: cst_location_value(location, :line),
          column: cst_location_value(location, :column),
          end_line: cst_location_value(location, :end_line),
          end_column: cst_location_value(location, :end_column),
          origin: location,
          ibex_repair: kind
        }.freeze
      end

      # @rbs (RepairPlan plan) -> String
      def repair_trace(plan)
        plan.edits.map { |edit| "#{edit.kind}(#{edit.token_name}@#{edit.position})" }.join(", ")
      end

      # @rbs () -> void
      def read_lookahead
        return read_repair_lookahead if @repair_policy

        read_compatible_lookahead
      end

      # @rbs () -> void
      def read_repair_lookahead
        buffer = @repair_input_buffer
        input = if buffer&.any?
                  buffer.shift
                else
                  repair_input_from_external(read_external_token)
                end
        assign_repair_input(input)
      end

      # @rbs (?display: bool) -> void
      def read_compatible_lookahead(display: true)
        token = read_external_token
        refresh_runtime_fast_path_after_user_code!
        if defined?(CST::ReusableSubtree) && token.is_a?(CST::ReusableSubtree)
          push_reusable_green_subtree(token)
          return
        end

        if token
          external_token, @lookahead_value, @lookahead_location = token
          @lookahead = external_token ? internal_token_id(external_token) : EOF_TOKEN
        else
          @lookahead = EOF_TOKEN
          @lookahead_value = nil
          @lookahead_location = nil
        end
        @runtime_fast_path = false unless nil.equal?(@lookahead_location)
        materialize_compatible_lookahead if display || @yydebug || @runtime_fast_path_hooks_mutated
      end

      # @rbs () -> void
      def materialize_compatible_lookahead
        if @runtime_fast_path
          @runtime_lookahead_token_display = nil
        else
          token_display = materialize_lookahead_token_display!
          trace("read #{token_display}") if @yydebug
        end
      end

      # @rbs () -> String
      def materialize_lookahead_token_display!
        token_display = @runtime_lookahead_token_display
        return token_display if token_display

        @runtime_lookahead_token_display = token_to_str(@lookahead)
      end

      # @rbs (runtime_value external_token, runtime_value value, runtime_value location) -> RepairInput
      def repair_input(external_token, value, location)
        token_id = parser_tables.fetch(:tokens)[external_token]
        if token_id
          return RepairInput.new(
            token_id: token_id, token_name: token_to_str(token_id), value: value, location: location
          )
        end

        RepairInput.new(
          token_id: -external_token.object_id.abs,
          token_name: external_token.inspect,
          value: value,
          location: location
        )
      end

      # @rbs (runtime_value token) -> RepairInput
      def repair_input_from_external(token)
        if token.nil? || token == false
          return RepairInput.new(token_id: EOF_TOKEN, token_name: token_to_str(EOF_TOKEN), value: nil, location: nil)
        end

        external_token, value, location = token
        if external_token.nil? || external_token == false
          return RepairInput.new(
            token_id: EOF_TOKEN,
            token_name: token_to_str(EOF_TOKEN),
            value: nil,
            location: location
          )
        end
        repair_input(external_token, value, location)
      end

      # @rbs (RepairInput input) -> void
      def enqueue_or_assign_repair_input(input)
        buffer = @repair_input_buffer || raise(ParseError, "(repair):1:1: repair input buffer is unavailable")
        if @lookahead.equal?(NO_LOOKAHEAD) && buffer.empty?
          assign_repair_input(input)
        else
          buffer << input
        end
      end

      # @rbs (RepairInput input) -> void
      def assign_repair_input(input)
        input.deleted.each { |deleted| preserve_deleted_repair_input(deleted) }
        @lookahead = input.token_id
        @lookahead_value = input.value
        @lookahead_location = input.location
        @runtime_lookahead_token_display = input.token_name
        if input.token_id.negative?
          @unknown_token_id = input.token_id
          @unknown_token_name = input.token_name
        end
        trace("read #{input.token_name}") if @yydebug
      end

      # @rbs () -> runtime_value
      def read_external_token
        source = @runtime_source
        return next_token unless source

        # No subtree starts in state -1: recovery counts single tokens, and attaches discarded input to the next one.
        if source.respond_to?(:next_for_state)
          recovering = @recovery_shifts.positive? || sync_recovery_active?
          return source.next_for_state(recovering ? -1 : @state_stack.last)
        end

        source.call
      rescue StopIteration
        false
      end

      # @rbs (runtime_value external_token) -> Integer
      def internal_token_id(external_token)
        token_id = parser_tables.fetch(:tokens)[external_token]
        return token_id if token_id

        @unknown_token_name = external_token.inspect
        @unknown_token_id = -external_token.object_id.abs
      end

      # @rbs () -> Hash[Symbol, runtime_value]
      def parser_tables
        tables = @runtime_parser_tables
        return tables if tables

        load_parser_tables
      end

      # @rbs () -> Hash[Symbol, runtime_value]
      def load_parser_tables
        self.class.__send__(:parser_tables)
      rescue NoMethodError
        raise ParseError, "(tables):1:1: #{self.class} must define .parser_tables"
      end

      # @rbs (runtime_value action) -> bool
      def error_action?(action)
        action.nil? || action.first == :error
      end

      # @rbs (runtime_value configured) -> [String?, String?]
      def configured_error_message(configured)
        return [nil, configured] unless configured.is_a?(Hash)

        error_id = configured[:id] || configured["id"]
        message = configured[:message] || configured["message"]
        [error_id, message]
      end

      # @rbs (String actual, Array[String] expected) -> Array[String]
      def token_suggestions(actual, expected)
        word = normalized_token_word(actual)
        return [] unless word

        threshold = word.length < 5 ? 1 : 2
        expected.filter_map do |candidate|
          candidate_word = normalized_token_word(candidate)
          candidate if candidate_word && edit_distance(word, candidate_word) <= threshold
        end
      end

      # @rbs (String token_name) -> String?
      def normalized_token_word(token_name)
        word = token_name.delete_prefix(":")
        word.upcase if word.match?(/\A[A-Za-z_][A-Za-z0-9_]*\z/)
      end

      # @rbs (String left, String right) -> Integer
      def edit_distance(left, right)
        previous = (0..right.length).to_a
        left.each_char.with_index(1) do |left_character, row|
          current = [row]
          right.each_char.with_index(1) do |right_character, column|
            current[column] = [
              current[column - 1] + 1,
              previous[column] + 1,
              previous[column - 1] + (left_character == right_character ? 0 : 1)
            ].min
          end
          previous = current
        end
        previous.last
      end

      # @rbs (Integer state) -> runtime_value
      def default_action(state)
        parser_tables.fetch(:default_actions, EMPTY_ROW)[state]
      end

      # @rbs (Hash[Symbol, runtime_value] tables) -> bool
      def track_locations?(tables)
        tables.fetch(:uses_locations, false) || !@runtime_observers.nil?
      end

      # @rbs (Hash[Symbol, runtime_value] tables) -> void
      def initialize_runtime_fast_path(tables)
        # steep:ignore:start
        install_location_stack(track_locations?(tables) ? [] : nil)
        # steep:ignore:end
        @runtime_fast_path = runtime_fast_path_eligible?(tables)
        install_runtime_fast_path_tracker! if @runtime_fast_path
      end

      # @rbs (?Class? singleton) -> void
      def install_runtime_fast_path_tracker!(singleton = nil)
        return if @runtime_fast_path_tracker_installed

        if singleton
          prepend_lookup = Module.instance_method(:prepend)
        elsif RUBY_ENGINE == "ruby"
          thread = ::Thread.current
          singleton_lookup = thread.thread_variable_get(:__ibex_runtime_parser_singleton_class_lookup)
          unless singleton_lookup.is_a?(UnboundMethod)
            singleton_lookup = Object.instance_method(:singleton_class)
            thread.thread_variable_set(:__ibex_runtime_parser_singleton_class_lookup, singleton_lookup)
          end
          singleton = singleton_lookup.bind_call(self)
          prepend_lookup = thread.thread_variable_get(:__ibex_runtime_parser_module_prepend_lookup)
          unless prepend_lookup.is_a?(UnboundMethod)
            prepend_lookup = Module.instance_method(:prepend)
            thread.thread_variable_set(:__ibex_runtime_parser_module_prepend_lookup, prepend_lookup)
          end
        else
          singleton = Object.instance_method(:singleton_class).bind_call(self)
          prepend_lookup = Module.instance_method(:prepend)
        end
        prepend_lookup.bind_call(singleton, FastPathMutationTracker)
        @runtime_fast_path_tracker_installed = true
        @runtime_fast_path_hooks_mutated = false
        @runtime_fast_path_singleton_ancestors = nil
      rescue FrozenError, TypeError
        @runtime_fast_path = false
        nil
      end

      # @rbs () -> void
      def install_runtime_fast_path_class_tracker!
        parser_class = self.class
        return if parser_class.instance_variable_get(:@__ibex_fast_path_class_tracker_installed) == true

        singleton = parser_class.singleton_class
        # Keep the same module object out of both a class and its superclass
        # callback chains; TruffleRuby can re-enter `super` in that topology.
        singleton.prepend(FastPathClassMutationTracker.dup)
        parser_class.instance_variable_set(:@__ibex_fast_path_hook_version, 0)
        parser_class.instance_variable_set(:@__ibex_fast_path_class_tracker_installed, true)
      rescue FrozenError, TypeError
        nil
      end

      # The generic driver remains authoritative whenever a public runtime
      # extension can observe a committed shift or reduction.
      # @rbs (Hash[Symbol, runtime_value] tables) -> bool
      def runtime_fast_path_eligible?(tables)
        !@syntax_only &&
          !@yydebug &&
          @runtime_observers.nil? &&
          @repair_policy.nil? &&
          !tables[:cst] &&
          !tables.fetch(:uses_locations, false) &&
          @location_stack.nil? &&
          runtime_fast_path_hooks_eligible?
      end

      # @rbs () -> bool
      def runtime_fast_path_hooks_eligible? # rubocop:disable Metrics/CyclomaticComplexity, Metrics/PerceivedComplexity
        cached = cached_runtime_fast_path_hooks_eligibility
        return cached unless cached.nil?

        lookup = Object.instance_method(:method)
        if RUBY_ENGINE == "ruby"
          thread = ::Thread.current
          cached_lookup = thread.thread_variable_get(:__ibex_runtime_parser_object_method_lookup)
          if cached_lookup.is_a?(UnboundMethod)
            lookup = cached_lookup
          else
            thread.thread_variable_set(:__ibex_runtime_parser_object_method_lookup, lookup)
          end
        end
        hooks_unchanged =
          runtime_method_unchanged?(lookup, :on_shift, :__ibex_fast_path_on_shift) &&
          runtime_method_unchanged?(lookup, :on_shift_location, :__ibex_fast_path_on_shift_location) &&
          runtime_method_unchanged?(lookup, :on_reduce, :__ibex_fast_path_on_reduce) &&
          runtime_method_unchanged?(lookup, :on_reduce_location, :__ibex_fast_path_on_reduce_location) &&
          runtime_method_unchanged?(lookup, :token_to_str, :__ibex_fast_path_token_to_str)
        return false unless hooks_unchanged
        return true unless @runtime_fast_path_tracker_installed

        tracker_effective = FastPathMutationTracker.effective_for?(self, lookup)
        if tracker_effective
          @runtime_fast_path_hooks_mutated = false
          singleton = Object.instance_method(:singleton_class).bind_call(self)
          @runtime_fast_path_singleton_ancestors = singleton.ancestors.freeze
        end
        tracker_effective
      end

      # @rbs () -> bool?
      def cached_runtime_fast_path_hooks_eligibility
        return nil unless @runtime_fast_path_tracker_installed && !@runtime_fast_path_hooks_mutated

        singleton = Object.instance_method(:singleton_class).bind_call(self)
        return false if singleton.frozen?
        return nil unless @runtime_fast_path_singleton_ancestors == singleton.ancestors

        runtime_fast_path_class_hooks_eligible?
      end

      # @rbs () -> bool
      def runtime_fast_path_class_hooks_eligible?
        install_runtime_fast_path_class_tracker!
        parser_class = self.class
        version = parser_class.instance_variable_get(:@__ibex_fast_path_hook_version) || 0
        cached = parser_class.instance_variable_get(:@__ibex_fast_path_hook_cache)
        return cached.fetch(1) if cached.is_a?(Array) && cached[0] == version

        eligible = FAST_PATH_HOOK_REFERENCES.all? do |name, reference|
          runtime_methods_equivalent?(
            parser_class.instance_method(name),
            Parser.instance_method(reference)
          )
        rescue NameError
          false
        end
        parser_class.instance_variable_set(:@__ibex_fast_path_hook_cache, [version, eligible].freeze)
        eligible
      rescue FrozenError, TypeError
        false
      end

      # @rbs (UnboundMethod lookup, Symbol name, Symbol reference) -> bool
      def runtime_method_unchanged?(lookup, name, reference)
        implementation = runtime_core_method(lookup, name)
        expected = runtime_core_method(lookup, reference)
        return false if implementation.nil? || expected.nil?

        runtime_methods_equivalent?(implementation, expected)
      end

      # Ruby 3.0 and 3.1 do not preserve UnboundMethod#== for an inherited
      # method and its alias even though both still identify the same body.
      # @rbs (Method | UnboundMethod implementation, Method | UnboundMethod expected) -> bool
      def runtime_methods_equivalent?(implementation, expected)
        return true if implementation == expected

        implementation.owner.equal?(expected.owner) &&
          implementation.original_name == expected.original_name &&
          implementation.source_location == expected.source_location
      end

      # Bypass an application-defined `method` helper while retaining Ruby's
      # complete singleton/prepend/subclass lookup semantics.
      # @rbs (UnboundMethod lookup, Symbol name) -> Method?
      def runtime_core_method(lookup, name)
        lookup.bind_call(self, name)
      rescue NameError
        nil
      end

      # Re-check after lexer and semantic-action callbacks because those are
      # supported points at which an application can install instrumentation.
      # A disabled fast path never becomes active again within the session.
      # @rbs () -> void
      def refresh_runtime_fast_path_after_user_code!
        return unless @runtime_fast_path

        @runtime_fast_path = false unless
          !@yydebug &&
          @runtime_observers.nil? &&
          @repair_policy.nil? &&
          @location_stack.nil? &&
          @semantic_error == false &&
          @accept_requested == false
      end

      # Keep allocation out of the ordinary two-element lexer path. If a
      # location first appears after values have already shifted, backfill the
      # parallel prefix with nil exactly once.
      # @rbs (runtime_value location) -> void
      def push_location(location)
        stack = @location_stack
        if stack
          stack << location
        elsif location
          new_stack = Array.new(@value_stack.length)
          new_stack << location
          # steep:ignore:start
          install_location_stack(new_stack)
          # steep:ignore:end
        end
      end

      # @rbs (Integer length) -> Array[runtime_value]
      def pop_reduction_locations(length)
        stack = @location_stack
        return Array.new(length) unless stack

        stack.pop(length)
      end

      # @rbs (runtime_value table, Integer row, Integer column) -> runtime_value
      def table_lookup(table, row, column)
        return table.lookup(row, column) if table.respond_to?(:lookup)

        table.fetch(row, EMPTY_ROW)[column]
      end

      # @rbs (String message) -> void
      def trace(message)
        @yydebug_output.puts("ibex: #{message}") if @yydebug
      end

      # @rbs (runtime_value value, Integer symbol_id) -> String
      def trace_value_suffix(value, symbol_id)
        return "" unless @yydebug

        printer = @trace_value_printer
        rendered = if printer
                     printer.call(value)
                   else
                     method_name = parser_tables.fetch(:value_printers, EMPTY_ROW)[symbol_id]
                     return "" unless method_name

                     __send__(method_name, value)
                   end
        " value=#{rendered}"
      rescue StandardError => e
        " value=<printer error: #{e.class}>"
      end
    end
    # rubocop:enable Metrics/ClassLength
  end
end
