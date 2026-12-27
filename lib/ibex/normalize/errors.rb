# frozen_string_literal: true

module Ibex
  # Collects the errors of separate rules, so that one run of Normalizer reports them all.
  module NormalizeErrors
    MAX_ERRORS = 20 #: Integer

    private

    # @rbs () { () -> void } -> void
    def collect_errors
      # @type self: Normalizer
      yield if @errors.length < MAX_ERRORS
    rescue Ibex::Error => e
      @parameter_worklist.clear
      @errors << e.message
    end

    # @rbs () -> void
    def raise_collected_errors
      # @type self: Normalizer
      errors = @errors #: Array[String]
      raise Ibex::Error, errors.uniq.first(MAX_ERRORS).join("\n") if errors.any?
    end
  end
end
