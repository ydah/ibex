# frozen_string_literal: true

require_relative "../test_helper"

class RaccReductionCodegenTest < Minitest::Test
  HELPERS = <<~RUBY
    ---- inner
    def parse_tokens(tokens) = (@tokens = tokens.map { |token| [token, token] }; do_parse)
    def next_token = @tokens.shift
  RUBY

  # Only the last terminal gives a rule its precedence, even when an earlier terminal has one and the last has none.
  def test_rule_without_precedence_on_its_last_terminal_shifts
    parsers(<<~GRAMMAR).each do |parser|
      class ReductionParser
      prechigh
        left C
        left A
      preclow
      rule
      start: name A { result = :reduced } | C B A { result = :shifted }
      name: C B
      end
      #{HELPERS}
    GRAMMAR
      assert_equal :shifted, parser.new.parse_tokens(%i[C B A])
    end
  end

  # The parser reads C to choose between the rules of `inner`. LALR merging lets it reduce, but C cannot follow `outer`.
  def test_only_possible_reduction_runs_with_a_token_in_hand
    parsers(<<~GRAMMAR).each do |parser|
      class ReductionParser
      token A B C D E X
      rule
      start: A outer E | X inner C
      outer: inner { result = [:outer, val[0]] }
      inner: B { result = :inner } | B D
      end
      #{HELPERS}
      def on_error(_token, _value, stack) = throw(:stack, stack)
    GRAMMAR
      assert_equal [:A, %i[outer inner]], catch(:stack) { parser.new.parse_tokens(%i[A B C]) }
    end
  end

  private

  def parsers(source)
    grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "reduction.y").parse).normalize
    automaton = Ibex::LALR::Builder.new(grammar).build
    %i[plain compact].map do |table|
      namespace = Module.new
      namespace.module_eval(Ibex::Codegen::Ruby.new(automaton, table: table).generate)
      namespace.const_get(:ReductionParser)
    end
  end
end
