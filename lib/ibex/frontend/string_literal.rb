# frozen_string_literal: true

module Ibex
  module Frontend
    # Reads a quoted literal the way Ruby does, except that `#{` in a double-quoted literal is plain text.
    module StringLiteral
      ESCAPE = /
        \\(?:u\{\s*(?<list>\h{1,6}(?:\s+\h{1,6})*)\s*\} | u(?<code>\h{4}) | x(?<hex>\h{1,2}) | (?<octal>[0-7]{1,3}) |
        (?<character>[^uxCMc])) | \\.{0,2}
      /mnx #: Regexp
      CHARACTERS = {
        "a" => "\a", "b" => "\b", "e" => "\e", "f" => "\f", "n" => "\n", "r" => "\r", "s" => " ", "t" => "\t",
        "v" => "\v", "\n" => ""
      }.freeze #: Hash[String, String]

      # @rbs (String literal) -> String
      def self.decode(literal)
        body = literal[1...-1] || ""
        return body.gsub(/\\([\\'])/) { Regexp.last_match(1).to_s } if literal.start_with?("'")

        decoded = body.b.gsub(ESCAPE) { |escape| character(escape, Regexp.last_match) }
        decoded.force_encoding(Encoding::UTF_8)
        raise "escapes do not form valid UTF-8 text" unless decoded.valid_encoding?

        decoded
      end

      # @rbs (String escape, MatchData? match) -> String
      def self.character(escape, match)
        parts = match&.named_captures || {}
        points = parts["list"] || parts["code"]
        return points.split.map(&:hex).pack("U*").b if points
        return [parts["hex"].hex].pack("C") if parts["hex"]
        return [parts["octal"].oct].pack("C") if parts["octal"]

        plain = parts["character"] || raise("unsupported escape #{escape}")
        CHARACTERS.fetch(plain, plain).b
      end
      private_class_method :character
    end
  end
end
