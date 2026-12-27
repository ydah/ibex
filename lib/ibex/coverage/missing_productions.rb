# frozen_string_literal: true
# rbs_inline: enabled

module Ibex
  module Coverage
    # Readable lines for the productions that no parse reduced.
    module MissingProductions
      class << self
        # @rbs (IR::Grammar grammar, Array[Integer] ids) -> Array[String]
        def lines(grammar, ids)
          missing = grammar.productions.select { |production| ids.include?(production.id) }
          missing.map do |production|
            lhs, *rhs = [production.lhs, *production.rhs].map { |id| grammar.symbol_by_id(id)&.name || id.to_s }
            rhs = ["%empty"] if rhs.empty?
            "  #{production.id}: #{lhs} -> #{rhs.join(' ')}#{source(production.origin)}"
          end
        end

        private

        # @rbs (Hash[Symbol, Object?] origin) -> String
        def source(origin)
          location = origin[:loc] #: IR::location?
          return "" unless location

          position = location.values_at(:file, :line, :column).join(":")
          expression = origin[:expression]
          expression ? " (#{expression} at #{position})" : " (#{position})"
        end
      end
    end
  end
end
