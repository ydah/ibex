# frozen_string_literal: true
# rbs_inline: enabled

require_relative "samples/coverage_goals"
require_relative "samples/shortest_derivations"

module Ibex
  # Generates bounded terminal sentences from Grammar IR.
  class Samples
    DEFAULT_MAX_EXPANSIONS = 100_000 #: Integer

    # @rbs @goals: CoverageGoals?

    # @rbs (IR::Grammar grammar, ?seed: Integer, ?max_tokens: Integer, ?max_depth: Integer,
    #   ?max_expansions: Integer, ?strategy: Symbol | String, ?path_length: Integer) -> void
    def initialize(grammar, seed: 0, max_tokens: 32, max_depth: 16, max_expansions: DEFAULT_MAX_EXPANSIONS,
                   strategy: :random, path_length: 1)
      raise ArgumentError, "max_tokens must be positive" unless max_tokens.positive?
      raise ArgumentError, "max_depth must be positive" unless max_depth.positive?
      raise ArgumentError, "max_expansions must be positive" unless max_expansions.positive?

      normalized_strategy = strategy.to_sym
      unless %i[random coverage].include?(normalized_strategy)
        raise ArgumentError, "strategy must be :random or :coverage"
      end
      raise ArgumentError, "path_length must be 1 or 2" unless [1, 2].include?(path_length)

      @grammar = grammar
      @random = Random.new(seed)
      @max_tokens = max_tokens
      @max_depth = max_depth
      @max_expansions = max_expansions
      @strategy = normalized_strategy
      @path_length = path_length
      @path_coverage = Hash.new(0) #: Hash[Array[Integer], Integer]
      @productions = grammar.productions.group_by(&:lhs)
      @shortest = ShortestDerivations.new(grammar)
      return unless @strategy == :coverage

      @goals = CoverageGoals.new(@productions, shortest: @shortest, path_coverage: @path_coverage,
                                               path_length: @path_length)
    end

    # @rbs (?count: Integer, ?rule: String?) -> Array[Array[String]]
    def generate(count: 1, rule: nil)
      raise ArgumentError, "count must be positive" unless count.positive?

      start = sampled_symbol(rule)
      minimum = @shortest.tokens(start.id)
      unless minimum
        raise Ibex::Error,
              "(samples):1:1: #{rule ? 'rule' : 'start symbol'} #{start.name} derives no terminal sentence"
      end

      if minimum > @max_tokens
        raise Ibex::Error, "(samples):1:1: minimum sentence needs #{minimum} tokens; limit is #{@max_tokens}"
      end
      if count > @max_expansions
        raise Ibex::Error, "(samples):1:1: count #{count} exceeds expansion limit #{@max_expansions}"
      end

      remaining_expansions = @max_expansions
      Array.new(count) do |index|
        # A sample that uses half of its share has to finish, so that the later ones do not exceed the limit.
        finish_at = remaining_expansions - (remaining_expansions / (count - index) / 2)
        sample, remaining_expansions = expand(start, remaining_expansions, finish_at)
        sample
      end
    end

    private

    # @rbs (String? rule) -> IR::GrammarSymbol
    def sampled_symbol(rule)
      symbol = @grammar.symbol(rule || @grammar.start)
      return symbol if symbol && (rule.nil? || symbol.nonterminal?)

      raise Ibex::Error, "(samples):1:1: #{rule ? "unknown rule #{rule.inspect}" : 'missing start symbol'}"
    end

    # @rbs (IR::GrammarSymbol start, Integer remaining_expansions, Integer finish_at) -> [Array[String], Integer]
    def expand(start, remaining_expansions, finish_at)
      result = [] #: Array[String]
      work = [[start.id, 0, [], false]] #: Array[[Integer, Integer, Array[Integer], bool]]
      pending_minimum = minimum_cost!(start.id)
      goals = coverage_goals(start.id)

      while (entry = work.pop)
        if remaining_expansions.zero?
          raise Ibex::Error, "(samples):1:1: expansion limit of #{@max_expansions} steps exceeded"
        end

        remaining_expansions -= 1
        symbol_id, depth, path, direct = entry
        pending_minimum -= minimum_cost!(symbol_id)
        symbol = symbol!(symbol_id)
        next result << symbol.name if symbol.terminal?

        budget = @max_tokens - result.length - pending_minimum
        depth = @max_depth if remaining_expansions < finish_at
        production, target = goals&.choose(path, symbol_id, budget, direct: direct)
        production ||= choose_production(symbol_id, budget, depth, path)
        pending_minimum += production.rhs.sum { |id| minimum_cost!(id) }
        work.concat(child_entries(production, depth + 1, record_path(path, production),
                                  direct ? production.rhs.length : target || 0))
      end

      [result, remaining_expansions]
    end

    # @rbs (Integer symbol_id) -> IR::GrammarSymbol
    def symbol!(symbol_id)
      @grammar.symbol_by_id(symbol_id) || raise(Ibex::Error, "(samples):1:1: missing symbol #{symbol_id}")
    end

    # The last entry is expanded first. Children before `target` take the direct way to their end.
    # @rbs (IR::Production production, Integer depth, Array[Integer] path, Integer target) ->
    #   Array[[Integer, Integer, Array[Integer], bool]]
    def child_entries(production, depth, path, target)
      entries = production.rhs.each_with_index.map do |id, position|
        [id, depth, path, position < target] #: [Integer, Integer, Array[Integer], bool]
      end
      entries.reverse
    end

    # @rbs (Array[Integer] path, IR::Production production) -> Array[Integer]
    def record_path(path, production)
      production_path = (path + [production.id]).last(@path_length)
      @path_coverage[production_path] += 1
      production_path
    end

    # Goals for the next sample, or nil when it cannot reach an unused production.
    # @rbs (Integer start_id) -> CoverageGoals?
    def coverage_goals(start_id)
      goals = @goals
      return unless goals

      goals.refresh
      goals if goals.choose([], start_id, @max_tokens, direct: false)
    end

    # @rbs (Integer nonterminal_id, Integer budget, Integer depth, Array[Integer] path) -> IR::Production
    def choose_production(nonterminal_id, budget, depth, path)
      candidates = bounded_productions(nonterminal_id, budget)
      candidates = @shortest.finishing(candidates, budget) if depth >= @max_depth
      return candidates.fetch(@random.rand(candidates.length)) if @strategy == :random

      minimum_coverage = candidates.map { |production| path_count(path, production) }.min
      least_covered = candidates.select { |production| path_count(path, production) == minimum_coverage }
      least_covered.fetch(@random.rand(least_covered.length))
    end

    # @rbs (Integer nonterminal_id, Integer budget) -> Array[IR::Production]
    def bounded_productions(nonterminal_id, budget)
      productions = @productions[nonterminal_id]
      raise Ibex::Error, "(samples):1:1: no bounded derivation for symbol #{nonterminal_id}" unless productions

      candidates = productions.select do |production|
        cost = @shortest.production_tokens(production)
        cost && cost <= budget
      end
      raise Ibex::Error, "(samples):1:1: no bounded derivation for symbol #{nonterminal_id}" if candidates.empty?

      candidates
    end

    # @rbs (Array[Integer] path, IR::Production production) -> Integer
    def path_count(path, production)
      @path_coverage[(path + [production.id]).last(@path_length)]
    end

    # @rbs (Integer symbol_id) -> Integer
    def minimum_cost!(symbol_id)
      @shortest.tokens(symbol_id) ||
        raise(Ibex::Error, "(samples):1:1: no bounded derivation for symbol #{symbol_id}")
    end
  end
end
