# frozen_string_literal: true
# rbs_inline: enabled

module Ibex
  # Base error raised for invalid grammars and command failures.
  class Error < StandardError
    # One message per problem, because one error can report several problems of a grammar.
    # @rbs () -> Array[String]
    def messages
      message.split(/\n(?=[^\n]*:\d+:\d+: )/)
    end
  end
end
