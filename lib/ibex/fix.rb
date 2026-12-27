# frozen_string_literal: true
# rbs_inline: enabled

require_relative "equiv"
require_relative "error_messages"
require_relative "configuration/analysis_grammar"

module Ibex
  # Bounded conflict-repair candidate generation and safety evaluation.
  # rubocop:disable Metrics/ClassLength -- candidate generation and its three safety gates share one target identity.
  class Fix
    # @rbs!
    #   type candidate = { category: String, description: String, source: String?, algorithm: Symbol }

    SCHEMA_VERSION = 3 #: Integer
    DIFF_CONTEXT_LINES = 3 #: Integer
    EXPECT = /^[ \t]*\Kexpect\s+\d+[ \t]*$/ #: Regexp
    EXPECT_RR = /^[ \t]*\K%expect-rr\s+\d+[ \t]*$/ #: Regexp
    LOWEST_LEVEL = /^[ \t]*(?:prechigh\b.*?\n\K(?=[ \t]*preclow\b)|preclow\b[^\n]*\n\K)/m #: Regexp
    private_constant :DIFF_CONTEXT_LINES, :EXPECT, :EXPECT_RR, :LOWEST_LEVEL
    CATEGORIES = %w[
      precedence_declaration precedence_override algorithm_change
      mechanical_rewrite
    ].freeze #: Array[String]
    ADVICE_CATEGORIES = %w[expectation_declaration recovery_quality].freeze #: Array[String]
    ADVICE_STATEMENT = "Advice does not eliminate the selected conflict and is not a verified repair." #: String

    class BudgetExceeded < Ibex::Error
      attr_reader :details #: Hash[Symbol, Object?]

      # @rbs (Hash[Symbol, Object?] details) -> void
      def initialize(details)
        @details = IR.deep_freeze(details)
        super("(fix):1:1: candidate or build budget was exhausted")
      end
    end

    attr_reader :sources #: Hash[String, String]

    # @rbs (String source, file: String, grammar: IR::Grammar, automaton: IR::Automaton, algorithm: Symbol,
    #   mode: Symbol, ?state: Integer?, ?conflict_index: Integer?, ?max_candidates: Integer, ?max_builds: Integer,
    #   ?equiv_max_tokens: Integer, ?equiv_max_configurations: Integer, ?equiv_samples: Integer,
    #   ?verify_max_states: Integer, ?verify_max_items: Integer,
    #   ?messages: ErrorMessages::Document?, ?message_file: String?) -> void
    # rubocop:disable Metrics/ParameterLists
    def initialize(source, file:, grammar:, automaton:, algorithm:, mode:, state: nil, conflict_index: nil,
                   max_candidates: 32, max_builds: 32, equiv_max_tokens: 8,
                   equiv_max_configurations: 50_000, equiv_samples: 100,
                   verify_max_states: 100_000, verify_max_items: 1_000_000,
                   messages: nil, message_file: nil)
      { max_candidates: max_candidates, max_builds: max_builds, equiv_max_tokens: equiv_max_tokens,
        equiv_max_configurations: equiv_max_configurations, equiv_samples: equiv_samples,
        verify_max_states: verify_max_states, verify_max_items: verify_max_items }.each do |name, value|
        raise ArgumentError, "#{name} must be positive" unless value.positive?
      end

      # The CLI passes bytes, which JSON reports cannot hold.
      source = source.dup.force_encoding(Encoding::UTF_8) if source.encoding == Encoding::BINARY
      @source = source
      if source.match?(/^# #{Regexp.escape(BisonImport::STRUCTURAL_STATUS_MARKER)}: incomplete$/)
        raise Ibex::Error,
              "(fix):1:1: cannot propose repairs for a structurally incomplete Bison import"
      end
      @file = file
      @grammar = grammar
      @automaton = automaton
      @algorithm = algorithm
      @mode = mode
      @requested_state = state
      @requested_conflict_index = conflict_index
      @max_candidates = max_candidates
      @max_builds = max_builds
      @equiv_max_tokens = equiv_max_tokens
      @equiv_max_configurations = equiv_max_configurations
      @equiv_samples = equiv_samples
      @verify_max_states = verify_max_states
      @verify_max_items = verify_max_items
      @messages = messages
      @message_file = message_file
      @sources = {}
      @builds = 0
    end
    # rubocop:enable Metrics/ParameterLists

    # @rbs () -> Hash[Symbol, Object?]
    def run
      state, index, conflict = select_target
      candidates = candidate_space(conflict)
      advice = advice_space(conflict)
      if candidates.length > @max_candidates
        details = {
          result: "budget_exhausted", phase: "candidate_enumeration",
          bounds: bounds, enumerated_candidates: candidates.length
        }
        raise BudgetExceeded, details
      end

      proposals = [] #: Array[Hash[Symbol, Object?]]
      rejections = [] #: Array[Hash[Symbol, Object?]]
      incomplete = false
      candidates.each do |candidate|
        outcome = evaluate_candidate(candidate, conflict)
        outcome_status = outcome.fetch(:status) #: String
        if outcome_status == "safe"
          corrected = outcome.fetch(:candidate) #: candidate
          proposals << proposal(corrected, outcome, conflict, proposals.length + 1)
        else
          outcome_reason = outcome.fetch(:reason) #: String
          incomplete ||= %w[equivalence_budget_exhausted verification_budget_exhausted]
                         .include?(outcome_reason)
          rejections << rejection(candidate, outcome)
        end
      end
      report = report_for(state, index, conflict, candidates, proposals, rejections, advice)
      raise BudgetExceeded, report.merge(result: "budget_exhausted", phase: "candidate_evaluation") if incomplete

      report
    end

    private

    # @rbs () -> [IR::AutomatonState, Integer, IR::conflict]
    def select_target
      automaton = @automaton #: IR::Automaton
      states = @requested_state ? [automaton.states.fetch(@requested_state)] : automaton.states
      states.each do |state|
        state.conflicts.each_with_index do |conflict, index|
          next if @requested_conflict_index && index != @requested_conflict_index
          next unless active_conflict?(conflict)

          return [state, index, conflict]
        end
      end
      raise Ibex::Error, "(fix):1:1: no unresolved conflict matches the requested target"
    rescue IndexError
      raise Ibex::Error, "(fix):1:1: requested state does not exist"
    end

    # @rbs (IR::conflict conflict) -> Array[candidate]
    def candidate_space(conflict)
      candidates = precedence_declaration_candidates(conflict)
      override = precedence_override_candidate(conflict)
      candidates << override if override
      candidates.concat(algorithm_candidates)
      rewrite = inline_candidate(conflict)
      candidates << rewrite if rewrite
      candidates
    end

    # @rbs (IR::conflict conflict) -> Array[Hash[Symbol, Object?]]
    def advice_space(conflict)
      [expectation_candidate(conflict), recovery_candidate(conflict)].compact.map do |candidate|
        source = candidate[:source]
        diff = source && source != @source ? unified_diff(@source, source) : nil
        {
          category: candidate.fetch(:category), description: candidate.fetch(:description),
          source_change: !diff.nil?, unified_diff: diff,
          statement: ADVICE_STATEMENT
        }
      end
    end

    # @rbs (IR::conflict conflict) -> Array[candidate]
    def precedence_declaration_candidates(conflict)
      return [] unless precedence_applies?(conflict)

      symbol = conflict.fetch(:symbol) #: String
      levels = %w[left right nonassoc %precedence].map { |associativity| [associativity, symbol] }
      other = undeclared_rule_terminal(conflict)
      # One `right` level for both terminals shifts, as the parser does without a declaration.
      levels << ["right", other, symbol] if other
      levels.map do |associativity, *symbols|
        source = insert_lowest_level("  #{associativity} #{symbols.join(' ')}\n")
        candidate(
          "precedence_declaration",
          "declare #{associativity} precedence for #{symbols.join(' and ')}",
          source: update_expectation(source, conflict)
        )
      end
    end

    # The terminal that gives the reduced rule its precedence, when neither side of the conflict has a level yet.
    # @rbs (IR::conflict conflict) -> String?
    def undeclared_rule_terminal(conflict)
      grammar = @grammar #: IR::Grammar
      value = conflict #: IR::shift_reduce_conflict
      production = grammar.productions.fetch(value.fetch(:reduce))
      return if production.precedence_override

      terminal = production.rhs.reverse.filter_map { |id| grammar.symbol_by_id(id) }.find(&:terminal?)
      return if terminal.nil? || terminal.precedence || terminal.name == value.fetch(:symbol)

      terminal.name unless grammar.symbol(value.fetch(:symbol))&.precedence
    end

    # @rbs (String level) -> String
    def insert_lowest_level(level)
      source = @source #: String
      declarations = source[0...source.index(/^[ \t]*rule\b/)] || source
      position = declarations.match(LOWEST_LEVEL)&.end(0)
      return insert_before_rule("preclow\n#{level}prechigh\n") unless position

      source.dup.insert(position, level)
    end

    # A grammar cannot give the reserved `$eof` a precedence.
    # @rbs (IR::conflict conflict) -> bool
    def precedence_applies?(conflict)
      conflict.fetch(:type).to_sym == :shift_reduce && conflict.fetch(:symbol) != "$eof"
    end

    # @rbs (IR::conflict conflict) -> candidate?
    def precedence_override_candidate(conflict)
      return unless precedence_applies?(conflict)

      value = conflict #: IR::shift_reduce_conflict
      grammar = @grammar #: IR::Grammar
      production = grammar.productions.fetch(value.fetch(:reduce))
      return if production.node

      line = production.origin.dig(:loc, :line)
      return unless line

      edited = update_expectation(append_to_line(line, " = #{value.fetch(:symbol)}"), conflict)
      candidate(
        "precedence_override",
        "override production #{production.id} precedence with #{value.fetch(:symbol)}",
        source: edited
      )
    end

    # @rbs () -> Array[candidate]
    def algorithm_candidates
      %i[ielr lr1].reject { |algorithm| algorithm == @algorithm }.map do |algorithm|
        candidate("algorithm_change", "construct with #{algorithm}", algorithm: algorithm)
      end
    end

    # @rbs (IR::conflict conflict) -> candidate?
    def inline_candidate(conflict)
      production_id = if conflict.fetch(:type).to_sym == :shift_reduce
                        shift_reduce = conflict #: IR::shift_reduce_conflict
                        shift_reduce.fetch(:reduce)
                      else
                        reduce_reduce = conflict #: IR::reduce_reduce_conflict
                        reduce_reduce.fetch(:reductions).first
                      end
      grammar = @grammar #: IR::Grammar
      source = @source #: String
      production = grammar.productions.fetch(production_id)
      lhs = grammar.symbol_by_id(production.lhs)&.name
      return unless lhs && !grammar.starts.include?(lhs)

      pattern = /^(\s*)#{Regexp.escape(lhs)}\s*:/
      return unless source.match?(pattern)

      edited = update_expectation(source.sub(pattern, "\\1%inline #{lhs}:"), conflict)
      candidate("mechanical_rewrite", "inline nonterminal #{lhs}", source: edited)
    end

    # @rbs (IR::conflict conflict) -> candidate
    def expectation_candidate(conflict)
      automaton = @automaton #: IR::Automaton
      directive = if conflict.fetch(:type).to_sym == :reduce_reduce
                    "%expect-rr #{automaton.conflict_summary.fetch(:rr)}\n"
                  else
                    "expect #{automaton.conflict_summary.fetch(:sr)}\n"
                  end
      candidate(
        "expectation_declaration", "acknowledge the current conflict count",
        source: replace_or_insert_expectation(directive)
      )
    end

    # @rbs (IR::conflict conflict) -> candidate?
    def recovery_candidate(conflict)
      production_id = if conflict.fetch(:type).to_sym == :shift_reduce
                        shift_reduce = conflict #: IR::shift_reduce_conflict
                        shift_reduce.fetch(:reduce)
                      else
                        reduce_reduce = conflict #: IR::reduce_reduce_conflict
                        reduce_reduce.fetch(:reductions).first
                      end
      grammar = @grammar #: IR::Grammar
      production = grammar.productions.fetch(production_id)
      lhs = grammar.symbol_by_id(production.lhs)&.name
      return unless lhs

      candidate(
        "recovery_quality", "prefer #{lhs} during error recovery",
        source: insert_before_rule("%on_error_reduce #{lhs}\n")
      )
    end

    # @rbs (String category, String description, ?source: String?, ?algorithm: Symbol?) -> candidate
    def candidate(category, description, source: nil, algorithm: nil)
      { category: category, description: description, source: source, algorithm: algorithm || @algorithm }
    end

    # @rbs (candidate candidate, IR::conflict target) -> Hash[Symbol, Object?]
    def evaluate_candidate(candidate, target)
      candidate_automaton = build_candidate(candidate)
      failure = conflict_safety_failure(candidate_automaton, target)
      return failure if failure

      candidate, candidate_automaton = correct_expectation(candidate, candidate_automaton, target)

      failure = verification_safety_failure(candidate_automaton)
      return failure if failure

      equivalence = Equiv.new(
        @automaton, candidate_automaton,
        sample_count: @equiv_samples, max_tokens: @equiv_max_tokens,
        max_configurations: @equiv_max_configurations,
        rule_map: identity_rule_map(candidate_automaton.grammar),
        verified: [candidate_automaton, *verified_original]
      ).run
      {
        status: "safe", candidate: candidate, automaton: candidate_automaton, equivalence: equivalence,
        removed_conflicts: active_conflicts(@automaton).length - active_conflicts(candidate_automaton).length
      }
    rescue Equiv::Difference
      { status: "rejected", reason: "bounded_language_or_tree_difference" }
    rescue Equiv::BudgetExceeded
      { status: "rejected", reason: "equivalence_budget_exhausted" }
    rescue Verify::BudgetExceeded
      { status: "rejected", reason: "verification_budget_exhausted" }
    rescue BudgetExceeded
      raise
    rescue Ibex::Error, ArgumentError => e
      { status: "rejected", reason: "candidate_build_failed", message: e.message }
    end

    # One edit can remove several conflicts, so write the number that is left.
    # @rbs (candidate original, IR::Automaton automaton, IR::conflict target) -> [candidate, IR::Automaton]
    def correct_expectation(original, automaton, target)
      source = original[:source]
      return [original, automaton] unless source

      reduce_reduce = target.fetch(:type).to_sym == :reduce_reduce
      met = automaton.conflict_summary.fetch(reduce_reduce ? :rr_expectation_met : :expectation_met)
      return [original, automaton] if met

      count = automaton.conflict_summary.fetch(reduce_reduce ? :rr : :sr)
      directive = reduce_reduce ? "%expect-rr #{count}" : "expect #{count}"
      corrected = candidate(
        original.fetch(:category), original.fetch(:description),
        source: source.sub(reduce_reduce ? EXPECT_RR : EXPECT, directive), algorithm: original.fetch(:algorithm)
      )
      [corrected, build_candidate(corrected)]
    end

    # @rbs (IR::Automaton candidate, IR::conflict target) -> Hash[Symbol, String]?
    def conflict_safety_failure(candidate, target)
      grammar = @grammar #: IR::Grammar
      automaton = @automaton #: IR::Automaton
      fingerprint = conflict_fingerprint(grammar, target)
      active = active_conflicts(candidate)
      original_active = active_conflicts(automaton)
      return { status: "rejected", reason: "target_conflict_remains" } if
        active.any? { |_state, conflict| conflict_fingerprint(candidate.grammar, conflict) == fingerprint }
      return { status: "rejected", reason: "conflict_count_did_not_decrease" } unless
        active.length < original_active.length

      { status: "rejected", reason: "other_conflicts_increased" } if
        increased_other_conflict?(candidate, fingerprint)
    end

    # @rbs (IR::Automaton candidate) -> Hash[Symbol, String]?
    def verification_safety_failure(candidate)
      verification = Verify::Verifier.new(
        candidate, max_states: @verify_max_states, max_items: @verify_max_items
      ).verify
      return { status: "rejected", reason: "candidate_failed_verification" } unless verification.valid?
      return { status: "rejected", reason: "conflict_expectation_mismatch" } unless
        candidate.conflict_summary.fetch(:expectation_met)
      return unless candidate.conflict_summary.key?(:rr_expectation_met) &&
                    !candidate.conflict_summary.fetch(:rr_expectation_met)

      { status: "rejected", reason: "conflict_expectation_mismatch" }
    end

    # Empty when the original is not valid, so that the comparison reports why.
    # @rbs () -> Array[IR::Automaton]
    def verified_original
      automaton = @automaton #: IR::Automaton
      @verified_original ||= [automaton].select { |original| Verify::Verifier.new(original).verify.valid? }
    end

    # @rbs (candidate candidate) -> IR::Automaton
    def build_candidate(candidate)
      builds = @builds #: Integer
      max_builds = @max_builds #: Integer
      raise BudgetExceeded, { result: "budget_exhausted", phase: "builds", bounds: bounds } if builds >= max_builds

      @builds = builds + 1
      source = candidate[:source]
      grammar = if source
                  ast = Frontend::Parser.new(source, file: @file, mode: @mode).parse
                  Normalizer.new(ast, mode: @mode).normalize
                else
                  @grammar
                end
      grammar = Configuration::AnalysisGrammar.for_algorithm(grammar, candidate.fetch(:algorithm))
      LALR::Builder.new(grammar, algorithm: candidate.fetch(:algorithm)).build
    end

    # @rbs (candidate candidate, Hash[Symbol, Object?] outcome, IR::conflict conflict, Integer number) ->
    #   Hash[Symbol, Object?]
    def proposal(candidate, outcome, conflict, number)
      id = format("FX%03d", number)
      source = candidate[:source]
      @sources[id] = source if source
      candidate_automaton = outcome.fetch(:automaton) #: IR::Automaton
      automaton = @automaton #: IR::Automaton
      grammar = @grammar #: IR::Grammar
      {
        id: id, category: candidate.fetch(:category), description: candidate.fetch(:description),
        algorithm: candidate.fetch(:algorithm), applyable: !source.nil?,
        unified_diff: source ? unified_diff(@source, source) : nil,
        eliminates: [conflict_fingerprint(grammar, conflict)],
        equivalence: outcome.fetch(:equivalence),
        side_effects: {
          states: {
            before: automaton.states.length, after: candidate_automaton.states.length,
            delta: candidate_automaton.states.length - automaton.states.length
          },
          removed_conflicts: outcome.fetch(:removed_conflicts),
          message_catalog: message_catalog_impact(candidate_automaton)
        }
      }
    end

    # @rbs (IR::Automaton candidate) -> Hash[Symbol, Object?]
    def message_catalog_impact(candidate)
      unless @messages
        empty = [] #: Array[String]
        return { status: "not_configured", moved: empty, uncovered: empty, unreachable: empty }
      end

      file = @message_file || "(messages)"
      automaton = @automaton #: IR::Automaton
      baseline = ErrorMessages.update(automaton, existing: @messages)
      changed = ErrorMessages.update(candidate, existing: @messages)
      {
        status: "evaluated", file: file,
        moved: changed.moved - baseline.moved,
        uncovered: changed.uncovered - baseline.uncovered,
        unreachable: changed.unreachable - baseline.unreachable
      }
    end

    # @rbs (candidate candidate, Hash[Symbol, Object?] outcome) -> Hash[Symbol, Object?]
    def rejection(candidate, outcome)
      {
        category: candidate.fetch(:category), description: candidate.fetch(:description),
        reason: outcome.fetch(:reason), message: outcome[:message]
      }
    end

    # @rbs (IR::AutomatonState state, Integer index, IR::conflict conflict, Array[candidate] candidates,
    #   Array[Hash[Symbol, Object?]] proposals, Array[Hash[Symbol, Object?]] rejections,
    #   Array[Hash[Symbol, Object?]] advice) -> Hash[Symbol, Object?]
    def report_for(state, index, conflict, candidates, proposals, rejections, advice)
      inventory = CATEGORIES.to_h do |category|
        values = candidates.select { |candidate| candidate.fetch(:category) == category }
        rejected = rejections.count do |entry|
          record = entry #: { category: String }
          record.fetch(:category) == category
        end
        [category, { enumerated: values.length, rejected: rejected,
                     safe: proposals.count do |entry|
                       record = entry #: { category: String }
                       record.fetch(:category) == category
                     end }]
      end
      {
        ibex_report: "fix", schema_version: SCHEMA_VERSION,
        result: proposals.empty? ? "no_safe_proposal" : "proposals_found",
        target: {
          id: "state-#{state.id}-conflict-#{index}", state: state.id, index: index,
          type: conflict.fetch(:type), symbol: conflict.fetch(:symbol),
          fingerprint: conflict_fingerprint(@grammar, conflict)
        },
        candidate_space: inventory, advice: advice,
        proposals: proposals, rejections: rejections,
        bounds: bounds,
        statement: Equiv::CAVEAT
      }
    end

    # @rbs (IR::Automaton automaton) -> Array[[IR::AutomatonState, IR::conflict]]
    def active_conflicts(automaton)
      automaton.states.flat_map do |state|
        state.conflicts.filter_map { |conflict| [state, conflict] if active_conflict?(conflict) }
      end
    end

    # @rbs (IR::conflict conflict) -> bool
    def active_conflict?(conflict)
      return true if conflict.fetch(:type).to_sym == :reduce_reduce

      conflict.fetch(:resolution).fetch(:by).to_sym == :default_shift
    end

    # @rbs (IR::Automaton candidate, String target_fingerprint) -> bool
    def increased_other_conflict?(candidate, target_fingerprint)
      before = conflict_counts(@automaton)
      after = conflict_counts(candidate)
      after.any? do |fingerprint, count|
        fingerprint != target_fingerprint && count > before.fetch(fingerprint, 0)
      end
    end

    # @rbs (IR::Automaton automaton) -> Hash[String, Integer]
    def conflict_counts(automaton)
      active_conflicts(automaton).each_with_object(Hash.new(0)) do |(_state, conflict), counts|
        counts[conflict_fingerprint(automaton.grammar, conflict)] += 1
      end
    end

    # @rbs (IR::Grammar grammar, IR::conflict conflict) -> String
    def conflict_fingerprint(grammar, conflict)
      if conflict.fetch(:type).to_sym == :shift_reduce
        shift_reduce = conflict #: IR::shift_reduce_conflict
        "shift_reduce:#{shift_reduce.fetch(:symbol)}:" \
          "#{production_shape(grammar, shift_reduce.fetch(:reduce))}"
      else
        reduce_reduce = conflict #: IR::reduce_reduce_conflict
        shapes = reduce_reduce.fetch(:reductions).map { |id| production_shape(grammar, id) }.sort
        "reduce_reduce:#{reduce_reduce.fetch(:symbol)}:#{shapes.join('|')}"
      end
    end

    # @rbs (IR::Grammar grammar, Integer id) -> String
    def production_shape(grammar, id)
      production = grammar.productions.fetch(id)
      lhs = grammar.symbol_by_id(production.lhs)&.name || production.lhs.to_s
      rhs = production.rhs.map { |symbol| grammar.symbol_by_id(symbol)&.name || symbol.to_s }
      "#{lhs}->#{rhs.join(' ')}"
    end

    # @rbs (IR::Grammar candidate_grammar) -> Hash[String, String]
    def identity_rule_map(candidate_grammar)
      grammar = @grammar #: IR::Grammar
      left = grammar.nonterminals.map(&:name)
      right = candidate_grammar.nonterminals.map(&:name)
      (left & right).to_h { |name| [name, name] }
    end

    # @rbs (String insertion) -> String
    def insert_before_rule(insertion)
      insert_before_rule_in(@source, insertion)
    end

    # @rbs (String source, String insertion) -> String
    def insert_before_rule_in(source, insertion)
      match = source.match(/^[ \t]*rule\b/)
      raise Ibex::Error, "(fix):1:1: source has no rule section" unless match

      offset = match.begin(0)
      raise Ibex::Error, "(fix):1:1: rule section has no source offset" unless offset

      source.dup.insert(offset, insertion)
    end

    # @rbs (Integer line_number, String suffix) -> String
    def append_to_line(line_number, suffix)
      source = @source #: String
      lines = source.lines
      line = lines.fetch(line_number - 1)
      ending = line.end_with?("\n") ? "\n" : ""
      lines[line_number - 1] = "#{line.delete_suffix("\n")}#{suffix}#{ending}"
      lines.join
    rescue IndexError
      raise Ibex::Error, "(fix):1:1: production source line is outside the root file"
    end

    # @rbs (String directive) -> String
    def replace_or_insert_expectation(directive)
      pattern = directive.start_with?("%expect-rr") ? EXPECT_RR : EXPECT
      source = @source #: String
      return source.sub(pattern, directive.chomp) if source.match?(pattern)

      insert_before_rule(directive)
    end

    # @rbs (String source, IR::conflict conflict) -> String
    def update_expectation(source, conflict)
      automaton = @automaton #: IR::Automaton
      if conflict.fetch(:type).to_sym == :reduce_reduce
        current = automaton.conflict_summary.fetch(:rr)
        directive = "%expect-rr #{[current - 1, 0].max}"
        pattern = EXPECT_RR
      else
        current = automaton.conflict_summary.fetch(:sr)
        directive = "expect #{[current - 1, 0].max}"
        pattern = EXPECT
      end
      return source.sub(pattern, directive) if source.match?(pattern)

      insert_before_rule_in(source, "#{directive}\n")
    end

    # @rbs (String before, String after) -> String
    def unified_diff(before, after)
      before_lines = before.lines.map { |line| line.delete_suffix("\n") }
      after_lines = after.lines.map { |line| line.delete_suffix("\n") }
      prefix = common_prefix_length(before_lines, after_lines)
      removed = before_lines.drop(prefix)
      added = after_lines.drop(prefix)
      suffix = common_prefix_length(removed.reverse, added.reverse)
      "--- #{@file}\n+++ #{@file}\n" + diff_hunk(
        before_lines.take(prefix).last(DIFF_CONTEXT_LINES), removed.take(removed.length - suffix),
        added.take(added.length - suffix), removed.last(suffix).take(DIFF_CONTEXT_LINES),
        start: prefix - [prefix, DIFF_CONTEXT_LINES].min + 1
      )
    end

    # @rbs (Array[String] leading, Array[String] removed, Array[String] added, Array[String] trailing,
    #   start: Integer) -> String
    def diff_hunk(leading, removed, added, trailing, start:)
      context = leading.length + trailing.length
      [
        "@@ -#{start},#{removed.length + context} +#{start},#{added.length + context} @@",
        *leading.map { |line| " #{line}" }, *removed.map { |line| "-#{line}" },
        *added.map { |line| "+#{line}" }, *trailing.map { |line| " #{line}" }
      ].join("\n") << "\n"
    end

    # @rbs (Array[String] left, Array[String] right) -> Integer
    def common_prefix_length(left, right)
      left.zip(right).take_while { |before, after| before == after }.length
    end

    # @rbs () -> Hash[Symbol, Integer]
    def bounds
      {
        max_candidates: @max_candidates, max_builds: @max_builds,
        equiv_samples: @equiv_samples, equiv_max_tokens: @equiv_max_tokens,
        equiv_max_configurations: @equiv_max_configurations,
        verify_max_states: @verify_max_states, verify_max_items: @verify_max_items
      }
    end
  end
  # rubocop:enable Metrics/ClassLength
end
