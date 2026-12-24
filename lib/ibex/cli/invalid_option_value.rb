# frozen_string_literal: true
# rbs_inline: enabled

require "optparse"

module Ibex
  # An invalid option value whose reason stays in the message. OptionParser otherwise replaces it with the option.
  class InvalidOptionValue < OptionParser::InvalidArgument
    # @rbs (String option, bool _inline_value) -> self
    def set_option(option, _inline_value)
      @args = ["#{option} (#{args.join(' ')})"]
      self
    end
  end
end
