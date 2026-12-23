# frozen_string_literal: true

require "set"

module Ibex
  module Analysis
    # Decides whether the grammar derives a token sequence, before precedence and conflict resolution (Earley 1970).
    class Recognizer
      # @rbs!
      #   type item = [Integer, Integer, Integer]
      #   type chart_set = { items: Array[item], seen: Set[item], waiting: Hash[Integer, Array[item]],
      #     empty: Set[Integer] }

      # @rbs @grammar: IR::Grammar
      # @rbs @start: Integer
      # @rbs @productions: Hash[Integer, Array[IR::Production]]

      # @rbs (IR::Grammar grammar, ?start: String) -> void
      def initialize(grammar, start: grammar.start)
        @grammar = grammar
        @start = symbol_id(start) || raise(ArgumentError, "unknown start symbol #{start.inspect}")
        @productions = grammar.productions.group_by(&:lhs)
      end

      # @rbs (Array[String] tokens) -> bool
      def accept?(tokens)
        chart = [new_set] #: Array[chart_set]
        predict(chart.fetch(0), @start, 0)
        tokens.each_with_index do |token, position|
          close(chart, position)
          chart << scan(chart.fetch(position), symbol_id(token))
          return false if chart.fetch(-1).fetch(:items).empty?
        end
        close(chart, tokens.length)
        chart.fetch(-1).fetch(:items).any? do |production, dot, origin|
          rule = @grammar.productions.fetch(production)
          origin.zero? && rule.lhs == @start && dot == rule.rhs.length
        end
      end

      private

      # @rbs (String name) -> Integer?
      def symbol_id(name) = @grammar.symbol(name)&.id

      # @rbs () -> chart_set
      def new_set
        { items: [], seen: Set.new, waiting: Hash.new { |hash, key| hash[key] = [] }, empty: Set.new }
      end

      # @rbs (chart_set set, item item) -> void
      def add(set, item)
        set.fetch(:items) << item if set.fetch(:seen).add?(item)
      end

      # @rbs (chart_set set, Integer symbol, Integer position) -> void
      def predict(set, symbol, position)
        @productions.fetch(symbol, []).each { |production| add(set, [production.id, 0, position]) }
      end

      # The item list grows while it is walked, so each item is handled once.
      # @rbs (Array[chart_set] chart, Integer position) -> void
      def close(chart, position)
        set = chart.fetch(position)
        set.fetch(:items).each do |item|
          production, dot, origin = item
          rule = @grammar.productions.fetch(production)
          symbol = rule.rhs[dot]
          if symbol.nil?
            complete(chart, position, rule.lhs, origin)
          else
            set.fetch(:waiting)[symbol] << item
            predict(set, symbol, position)
            add(set, [production, dot + 1, origin]) if set.fetch(:empty).include?(symbol)
          end
        end
      end

      # @rbs (Array[chart_set] chart, Integer position, Integer symbol, Integer origin) -> void
      def complete(chart, position, symbol, origin)
        set = chart.fetch(position)
        set.fetch(:empty) << symbol if origin == position
        chart.fetch(origin).fetch(:waiting).fetch(symbol, []).each do |production, dot, start|
          add(set, [production, dot + 1, start])
        end
      end

      # @rbs (chart_set set, Integer? token) -> chart_set
      def scan(set, token)
        following = new_set
        waiting = token ? set.fetch(:waiting).fetch(token, []) : [] #: Array[item]
        waiting.each { |production, dot, origin| add(following, [production, dot + 1, origin]) }
        following
      end
    end
  end
end
