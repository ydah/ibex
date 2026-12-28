# frozen_string_literal: true

module Ibex
  module TestSupport
    # Yields copies of a JSON document that differ from it in one place.
    module JSONCorruptions
      VALUES = [
        nil, "", "x", "$eof", "a\nb", -1, 0, 9999, 1.5, true, false, [], {}, ["x"], { "zzz" => 1 }
      ].freeze
      # Entries of a list are alike, so a few places stand for all that have the same path and type.
      SAMPLES = 2

      class << self
        def each(document)
          counts = Hash.new(0)
          paths(document).each do |path|
            value = document.dig(*path)
            pattern = path.map { |key| key.is_a?(Integer) ? "*" : key }.join(".")
            next if (counts[[pattern, value.class]] += 1) > SAMPLES

            changes(value).each { |name, change| yield pattern, name, replace(document, path, change) }
          end
        end

        private

        def paths(value, prefix = [])
          children = case value
                     when Hash then value
                     when Array then value.each_with_index.to_h { |child, index| [index, child] }
                     else {}
                     end
          children.flat_map { |key, child| [[*prefix, key], *paths(child, [*prefix, key])] }
        end

        def changes(value)
          named = VALUES.reject { |other| other.eql?(value) }.to_h { |other| [JSON.generate(other), ->(_) { other }] }
          named["(deleted)"] = nil
          case value
          when Hash then named["(extra key)"] = ->(old) { old.merge("zzz" => 1) }
          when Integer then named["(next)"] = ->(old) { old + 1 }
          when Array
            named["(repeated entry)"] = ->(old) { [*old, old.last] } if value.any?
            named["(reversed)"] = lambda(&:reverse) if value != value.reverse
          end
          named
        end

        def replace(value, path, change)
          key, *rest = path
          copy = value.dup
          if rest.any? then copy[key] = replace(copy[key], rest, change)
          elsif change then copy[key] = change.call(copy[key])
          else copy.is_a?(Hash) ? copy.delete(key) : copy.delete_at(key)
          end
          copy
        end
      end
    end
  end
end
