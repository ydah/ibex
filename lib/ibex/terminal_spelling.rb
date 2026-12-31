# frozen_string_literal: true

require_relative "error"
require_relative "frontend/syntax_hints"

module Ibex
  # Resolves the name of a terminal that a user writes on the command line.
  module TerminalSpelling
    LITERAL = /\A(["'])(.*)\1\z/m #: Regexp

    # A shell removes quotes, so a literal is also found with other quotes or without them.
    # @rbs (Array[IR::GrammarSymbol] terminals, String spelling) -> IR::GrammarSymbol?
    def self.literal(terminals, spelling)
      text = spelling[LITERAL, 2] || spelling
      found = terminals.select { |terminal| terminal.name[LITERAL, 2] == text }
      found.first if found.one?
    end

    # @rbs (Array[IR::GrammarSymbol] terminals, String spelling) -> String
    def self.hint(terminals, spelling)
      candidates = terminals.reject(&:reserved)
      hint = Frontend::SyntaxHints.similar_name(spelling, candidates.map(&:name))
      hint.empty? ? Frontend::SyntaxHints.similar_name(spelling, candidates.filter_map(&:display_name)) : hint
    end
  end
end
