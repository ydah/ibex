# frozen_string_literal: true
# rbs_inline: enabled

module Ibex
  class Equiv
    # Turns a context in which two tables act differently into token sequences that may show the difference.
    # The caller must run them, because conflict resolution can reject a sequence that the grammar derives.
    class ContextWitness
      # The states below the top never change, so the height and the top state identify a stack.
      # @rbs!
      #   type position = [Integer, Integer]

      # @rbs @grammar: IR::Grammar
      # @rbs @sides: Array[[IR::Automaton, Machine]]
      # @rbs @yields: Hash[Integer, Array[String]]

      # @rbs (IR::Grammar grammar, Array[[IR::Automaton, Machine]] sides) -> void
      def initialize(grammar, sides)
        @grammar = grammar
        @sides = sides
        @yields = shortest_yields
      end

      # @rbs (Verify::ContextComparison::Difference difference) -> Array[Array[String]]
      def candidates(difference)
        prefix = tokens(difference.symbols.map { |name| symbol_id(name) })
        return [] unless prefix
        return [prefix] if difference.terminal == "$eof"

        terminal = tokens([symbol_id(difference.terminal)])
        terminal ? completions(prefix + terminal) : []
      end

      private

      # @rbs (String name) -> Integer
      def symbol_id(name) = @grammar.symbol(name)&.id || raise(Ibex::Error, "missing grammar symbol #{name}")

      # @rbs (Array[String] prefix) -> Array[Array[String]]
      def completions(prefix)
        @sides.filter_map do |automaton, machine|
          reached = machine.run(prefix)
          suffix = completion(automaton, reached.stack) unless reached.status
          prefix + suffix if suffix
        end.uniq
      end

      # The fewest tokens that complete every open production.
      # @rbs (IR::Automaton automaton, Array[Integer] stack) -> Array[String]?
      def completion(automaton, stack)
        pending = { [stack.length, stack.fetch(-1)] => [] } #: Hash[position, Array[String]]
        done = {} #: Hash[position, bool]
        while (position, suffix = pending.min_by { |_position, tokens| tokens.length })
          return suffix if accepting?(automaton, position)

          pending.delete(position)
          done[position] = true
          reductions(automaton, stack, position).each do |target, rest|
            known = pending[target]
            next if done[target] || (known && known.length <= suffix.length + rest.length)

            pending[target] = suffix + rest
          end
        end
      end

      # @rbs (IR::Automaton automaton, position position) -> bool
      def accepting?(automaton, position)
        automaton.states.fetch(position.last).items.any? { |item| item.production.negative? && item.dot == 1 }
      end

      # The positions after each open production of the top state, and the tokens that complete it.
      # @rbs (IR::Automaton automaton, Array[Integer] stack, position position) -> Array[[position, Array[String]]]
      def reductions(automaton, stack, position)
        height, top = position
        automaton.states.fetch(top).items.filter_map do |item|
          below = height - item.dot
          next if item.dot.zero? || item.production.negative? || !below.positive?

          production = @grammar.productions.fetch(item.production)
          target = automaton.states.fetch(stack.fetch(below - 1)).gotos[production.lhs]
          rest = tokens(production.rhs.drop(item.dot))
          [[below + 1, target], rest] if target && rest
        end
      end

      # @rbs (Array[Integer] symbol_ids) -> Array[String]?
      def tokens(symbol_ids)
        symbol_ids.flat_map { |id| @yields[id] || (return nil) }
      end

      # @rbs () -> Hash[Integer, Array[String]]
      def shortest_yields
        @yields = @grammar.terminals.reject(&:reserved).to_h { |terminal| [terminal.id, [terminal.name]] }
        loop do
          changed = false
          @grammar.productions.each do |production|
            candidate = tokens(production.rhs)
            known = @yields[production.lhs]
            next if candidate.nil? || (known && known.length <= candidate.length)

            @yields[production.lhs] = candidate
            changed = true
          end
          return @yields unless changed
        end
      end
    end
  end
end
