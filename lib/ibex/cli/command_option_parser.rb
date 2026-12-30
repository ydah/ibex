# frozen_string_literal: true

require "optparse"
require_relative "invalid_option_value"

module Ibex
  # Adds the accepted values to the error for a value outside a fixed list.
  class CommandOptionParser < OptionParser
    # @rbs (Array[String] arguments) -> Array[String]
    def parse(arguments)
      super
    rescue InvalidOptionValue
      raise
    rescue OptionParser::InvalidArgument => e
      values = accepted_values(e.args.first.to_s)
      e.args[-1] = "#{e.args.last} (use #{values.join(', ')})" if values
      raise
    end

    private

    # @rbs (String option) -> Array[String]?
    def accepted_values(option)
      name = option[/\A--([^=]+)/, 1]
      pattern = search(:long, name)&.pattern if name
      pattern.keys.map(&:to_s) if pattern.is_a?(Hash)
    end
  end
end
