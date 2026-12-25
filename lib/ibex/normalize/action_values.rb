# frozen_string_literal: true
# rbs_inline: enabled

module Ibex
  # Finds literal reads of `val` in an action that no symbol fills.
  module NormalizeActionValues
    READ = /\bval\[\s*(-?\d+)\s*\]/ #: Regexp
    REBINDING = ["=", "<<", "|", ","].freeze #: Array[String]

    # Each result is the read, its line in the code, and its zero-based column.
    # @rbs (String code, Integer length) -> Array[[String, Integer, Integer]]
    def self.missing(code, length)
      return [] if code.scan(READ).flatten.all? { |index| filled?(index.to_i, length) }

      tokens = tokens(code)
      return [] if tokens.each_cons(2).any? { |left, right| rebinds?(left[2], right[2]) }

      tokens.each_index.filter_map do |index|
        read = read_at(tokens, index)
        line, column = tokens[index][0]
        [read, line, column] if read && !filled?(read[/-?\d+/].to_i, length)
      end
    end

    # @rbs (Integer index, Integer length) -> bool
    def self.filled?(index, length) = index.between?(-length, length - 1)
    private_class_method :filled?

    # @rbs (String code) -> Array[untyped]
    def self.tokens(code)
      require "ripper"
      Object.const_get(:Ripper).__send__(:lex, code).reject { |token| token[1] == :on_sp }
    end
    private_class_method :tokens

    # @rbs (Array[untyped] tokens, Integer index) -> String?
    def self.read_at(tokens, index)
      return unless tokens[index][2] == "val"
      return if index.positive? && %w[. &.].include?(tokens[index - 1][2])

      tokens[index, 5].to_a.map { |token| token[2] }.join[READ]
    end
    private_class_method :read_at

    # @rbs (String left, String right) -> bool
    def self.rebinds?(left, right)
      (left == "val" && REBINDING.include?(right)) || (left == "|" && right == "val")
    end
    private_class_method :rebinds?
  end
end
