# frozen_string_literal: true
# rbs_inline: enabled

module Ibex
  module Frontend
    # Advice that follows a syntax error, for notation of other generators and for misspelled declarations.
    module SyntaxHints
      NOTATIONS = {
        "%token" => "write `token NAME`", "%start" => "write `start NAME`", "%expect" => "write `expect NUMBER`",
        "%left" => "write `left NAME` between `prechigh` and `preclow`",
        "%right" => "write `right NAME` between `prechigh` and `preclow`",
        "%nonassoc" => "write `nonassoc NAME` between `prechigh` and `preclow`",
        "%prec" => "write `= NAME`", "%%" => "write `rule` before the rules and `end` after them",
        "%{" => "write the code after `---- header` at the end of the file",
        "->" => "write `:` after the name of a rule", "//" => "start a comment with `#`",
        "----" => "write `----` at the start of the line"
      }.freeze #: Hash[String, String]
      # The expected and the actual token.
      MISPLACED = {
        ["rule", ":"] => "; write `rule` before the first rule",
        ["a grammar symbol", ":"] => "; write `rule` before the first rule",
        ["rule", ","] => "; separate the symbols with spaces",
        ["a grammar symbol", ","] => "; separate the symbols with spaces",
        [":", "::"] => "; write `:` after the name of a rule"
      }.freeze #: Hash[[String, String], String]
      DECLARATIONS = %w[
        token prechigh preclow options expect start convert rule pragma include import lexer display type parser
      ].freeze #: Array[String]
      ASSOCIATIONS = %w[left right nonassoc precedence].freeze #: Array[String]
      PRAGMAS = %w[extended cst].freeze #: Array[String]

      # @rbs (String rest, ?first: bool) -> String
      def self.for_notation(rest, first: false)
        return "; run `ibex import bison` to convert a Bison grammar" if first && rest.start_with?("%")
        return for_character(rest[0].to_s) unless rest[0].to_s.ascii_only?

        return "; write `---- #{Regexp.last_match(1)}`" if rest =~ /\A--?-?[ \t]*(header|inner|footer)\b/

        advice = NOTATIONS[rest[%r{\A(?:%[a-z]+|%%|%\{|->|//|----)}].to_s]
        advice ? "; #{advice}" : ""
      end

      # Some characters are invisible or look like an ASCII character, such as a full-width colon.
      # @rbs (String character) -> String
      def self.for_character(character)
        plain = character.unicode_normalize(:nfkc)
        code = format(" (U+%04X)", character.ord)
        plain.ascii_only? ? "#{code}; did you mean #{plain.inspect}?" : code
      end

      # @rbs (String expected, Token? token) -> String
      def self.for_token(expected, token)
        name = token&.value.to_s
        case expected
        when "a declaration or rule" then name == "//" ? for_notation(name) : for_declaration(name)
        when ASSOCIATIONS.join(" or ") then similar_name(name, ASSOCIATIONS)
        when "a quoted string" then token&.type == :identifier ? "; put it in quotes" : ""
        when /\Aa precedence symbol or (?:preclow|prechigh)\z/
          name == ":" ? "; write `#{expected.split.last}` before `rule`" : ""
        else MISPLACED.fetch([expected, name], "")
        end
      end

      # In extended mode, NAME: at the start of an indented line names a value and does not start a rule.
      # @rbs (String name, Location location) -> String
      def self.for_indented_name(name, location)
        "; #{name}: on line #{location.line} does not start a rule, because it is indented more than the rule before it"
      end

      # @rbs (Token name) -> String
      def self.for_conversion(name)
        name.value == "rule" ? "; write `end` after the last conversion" : ""
      end

      # @rbs (String name) -> String
      def self.for_declaration(name)
        return "" unless name.match?(/\A[A-Za-z_]/) && name != "end"
        return "; #{NOTATIONS.fetch("%#{name}")}" if NOTATIONS.key?("%#{name}") && ASSOCIATIONS.include?(name)

        similar = similar_name(name, DECLARATIONS)
        similar.empty? ? "; write `rule` before the first rule" : similar
      end
      private_class_method :for_declaration

      # @rbs (String name, Array[String] candidates) -> String
      def self.similar_name(name, candidates)
        return "" unless Object.const_defined?(:DidYouMean)

        similar = Object.const_get(:DidYouMean)::SpellChecker.new(dictionary: candidates).correct(name).first
        similar ? "; did you mean `#{similar}`?" : ""
      end
    end
  end
end
