# frozen_string_literal: true
# rbs_inline: enabled

module Ibex
  class Samples
    # Leads an expansion to productions that no sample has used yet.
    class CoverageGoals
      # The shortest way from a nonterminal to an unused path: the production to take, and the position of the child
      # that leads there.
      Route = Struct.new(
        :tokens, #: Integer
        :production, #: IR::Production
        :position, #: Integer
        :target #: Array[Integer]
      )

      # @rbs @productions: Hash[Integer, Array[IR::Production]]
      # @rbs @shortest: ShortestDerivations
      # @rbs @costs: Hash[Integer, Integer]
      # @rbs @path_coverage: Hash[Array[Integer], Integer]
      # @rbs @path_length: Integer
      # @rbs @unused: Hash[[Integer?, Integer], Array[IR::Production]]
      # @rbs @uses: Hash[Integer, Array[[IR::Production, Integer]]]
      # @rbs @routes: Hash[Integer, Route]

      # @rbs (Hash[Integer, Array[IR::Production]] productions, shortest: ShortestDerivations,
      #   path_coverage: Hash[Array[Integer], Integer], path_length: Integer) -> void
      def initialize(productions, shortest:, path_coverage:, path_length:)
        @shortest = shortest
        @costs = {}
        # Without the productions that never end, and sorted from the shortest derivation.
        @productions = productions.transform_values { |values| finite_productions(values) }
        @path_coverage = path_coverage
        @path_length = path_length
        @unused = {}
        @uses = child_uses
        @routes = {}
      end

      # Find the routes again, because the last sample used some of the targets.
      # @rbs () -> void
      def refresh
        @routes = {}
        queue = [] #: Array[Integer]
        @uses.each do |child, uses|
          uses.each do |production, position|
            unused = unused_production([production.id], child)
            next unless unused

            add_route(queue, production, position, @costs.fetch(unused.id), path_key([production.id], unused))
          end
        end
        while (child = queue.shift)
          route = @routes.fetch(child)
          @uses.fetch(child, []).each do |production, position|
            add_route(queue, production, position, route.tokens, route.target)
          end
        end
      end

      # The production to take within the budget, with the position of the child that leads on to the target. A `direct`
      # nonterminal stands before that child, so it ends soon and leaves the budget to the target.
      # @rbs (Array[Integer] path, Integer nonterminal, Integer budget, direct: bool) -> [IR::Production, Integer?]?
      def choose(path, nonterminal, budget, direct:)
        unused = unused_production(path, nonterminal)
        return [unused, nil] if unused && @costs.fetch(unused.id) <= budget
        return [@productions.fetch(nonterminal).fetch(0), nil] if direct

        route = @routes[nonterminal]
        [route.production, route.position] if route && route.tokens <= budget && @path_coverage[route.target].zero?
      end

      private

      # @rbs (Array[IR::Production] productions) -> Array[IR::Production]
      def finite_productions(productions)
        ranks = productions.to_h { |production| [production.id, @shortest.rank(production)] }.compact
        finite = productions.select { |production| ranks.key?(production.id) }
        finite.each { |production| @costs[production.id] = @shortest.production_tokens(production) || 0 }
        finite.sort_by { |production| [ranks.fetch(production.id), production.id] }
      end

      # @rbs () -> Hash[Integer, Array[[IR::Production, Integer]]]
      def child_uses
        uses = {} #: Hash[Integer, Array[[IR::Production, Integer]]]
        @productions.each_value do |values|
          values.each do |production|
            production.rhs.each_with_index do |child, position|
              (uses[child] ||= []) << [production, position] if @productions.key?(child)
            end
          end
        end
        uses
      end

      # @rbs (Array[Integer] queue, IR::Production production, Integer position, Integer child_tokens,
      #   Array[Integer] target) -> void
      def add_route(queue, production, position, child_tokens, target)
        minimum = @shortest.tokens(production.rhs.fetch(position)) || 0
        tokens = @costs.fetch(production.id) - minimum + child_tokens
        current = @routes[production.lhs]
        return if current && current.tokens <= tokens

        @routes[production.lhs] = Route.new(tokens, production, position, target)
        queue << production.lhs
      end

      # The cheapest unused production. Coverage only grows, so used ones are dropped for good.
      # @rbs (Array[Integer] path, Integer nonterminal) -> IR::Production?
      def unused_production(path, nonterminal)
        parent = @path_length > 1 ? path.last : nil
        remaining = (@unused[[parent, nonterminal]] ||= @productions.fetch(nonterminal).dup)
        remaining.shift while (first = remaining.first) && @path_coverage[path_key(path, first)].positive?
        remaining.first
      end

      # @rbs (Array[Integer] path, IR::Production production) -> Array[Integer]
      def path_key(path, production)
        (path + [production.id]).last(@path_length)
      end
    end
  end
end
