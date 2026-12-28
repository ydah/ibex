# frozen_string_literal: true
# rbs_inline: enabled

module Ibex
  module Runtime
    # The deterministic source span assigned to a reduced nonterminal.
    #
    # Terminal stack entries retain the application-owned location object
    # supplied by the lexer. A reduction wraps the outer boundaries in this
    # immutable value so actions can distinguish synthesized spans.
    class LocationSpan
      attr_reader :start #: Object?
      attr_reader :finish #: Object?

      # @rbs (start: Object?, finish: Object?, ?empty: bool) -> void
      def initialize(start:, finish:, empty: false)
        @start = start
        @finish = finish
        @empty = empty
        freeze
      end

      # Build a span for an LR reduction. Nonempty reductions cover the first
      # through last located RHS entry. Empty entries at the end do not count,
      # because their location belongs to the lookahead. Empty reductions are
      # zero-width at the current lookahead location.
      # @rbs (Array[Object?] locations, lookahead: Object?) -> LocationSpan?
      def self.for_reduction(locations, lookahead:)
        if locations.empty?
          return unless lookahead

          boundary = boundary_start(lookahead)
          return new(start: boundary, finish: boundary, empty: true)
        end

        locations = locations.compact if locations[0].nil? || locations[-1].nil?
        return if locations.empty?

        locations = without_trailing_empty_spans(locations) if empty_span?(locations[-1])
        last = locations[-1]
        return last if last.is_a?(LocationSpan) && last.empty?

        new(start: boundary_start(locations[0]), finish: boundary_finish(last))
      end

      # Whether this is the zero-width span of an empty production.
      # @rbs () -> bool
      def empty?
        @empty
      end

      # @rbs () -> Object?
      def file = location_value(@start, :file)

      # @rbs () -> Object?
      def line = location_value(@start, :line)

      # @rbs () -> Object?
      def column = location_value(@start, :column)

      # @rbs () -> Object?
      def source_line = location_value(@start, :source_line)

      # @rbs () -> Object?
      def end_file
        return file if empty?

        location_value(@finish, :end_file) || location_value(@finish, :file)
      end

      # @rbs () -> Object?
      def end_line
        return line if empty?

        location_value(@finish, :end_line) || location_value(@finish, :line)
      end

      # @rbs () -> Object?
      def end_column
        return column if empty?

        location_value(@finish, :end_column) || location_value(@finish, :column)
      end

      # @rbs () -> Hash[Symbol, Object?]
      def to_h
        {
          file: file, line: line, column: column,
          end_file: end_file, end_line: end_line, end_column: end_column,
          empty: empty?
        }
      end

      class << self
        private

        # @rbs (Object? location) -> Object?
        def boundary_start(location)
          location.is_a?(LocationSpan) ? location.start : location
        end

        # @rbs (Object? location) -> bool
        def empty_span?(location) = location.is_a?(LocationSpan) && location.empty?

        # Keeps the first entry, so that a reduction of empty entries only is empty as well.
        # @rbs (Array[Object?] locations) -> Array[Object?]
        def without_trailing_empty_spans(locations)
          locations.first((locations.rindex { |location| !location.nil? && !empty_span?(location) } || 0) + 1)
        end

        # @rbs (Object? location) -> Object?
        def boundary_finish(location)
          location.is_a?(LocationSpan) ? location.finish : location
        end
      end

      private

      # @rbs (Object? location, Symbol key) -> Object?
      def location_value(location, key)
        return location.public_send(key) if location.respond_to?(key)
        return location[key] || location[key.to_s] if location.is_a?(Hash)

        nil
      end
    end
  end
end
