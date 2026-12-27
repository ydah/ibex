# frozen_string_literal: true
# rbs_inline: enabled

module Ibex
  module Coverage
    # Readable lines for the productions that no parse reduced.
    module MissingProductions
      class << self
        # @rbs (IR::Grammar grammar, Array[Integer] ids) { (IR::location) -> String } -> Array[String]
        def lines(grammar, ids, &file)
          missing = grammar.productions.select { |production| ids.include?(production.id) }
          missing.map do |production|
            lhs, *rhs = [production.lhs, *production.rhs].map { |id| grammar.symbol_by_id(id)&.name || id.to_s }
            rhs = ["%empty"] if rhs.empty?
            "  #{production.id}: #{lhs} -> #{rhs.join(' ')}#{source(production.origin, &file)}"
          end
        end

        private

        # @rbs (Hash[Symbol, Object?] origin) { (IR::location) -> String } -> String
        def source(origin)
          location = origin[:loc] #: IR::location?
          return "" unless location

          position = "#{yield(location)}:#{location[:line]}:#{location[:column]}"
          expression = origin[:expression]
          expression ? " (#{expression} at #{position})" : " (#{position})"
        end
      end
    end
  end
end
