# frozen_string_literal: true

require_relative "../test_helper"

# A state without an action for the token still runs its most frequent reduction, as racc does, but after `on_error`.
# The log has the number of each action, and E with the value of each reported token.
class RecoveryReductionsTest < Minitest::Test
  CASES = [
    ["s: x { @log << 1 } | error B { @log << 2 }\nx: A { @log << 3 } | A C { @log << 4 }", "A A", "EA 3 1"],
    # One of two reductions is more frequent.
    ["s: x { @log << 1 } | error B { @log << 2 }\nx: y x { @log << 3 } | '<' { @log << 4 } | C { @log << 5 }\n" \
     "y: A y { @log << 6 } | C { @log << 7 }", "C B", "EB 7 2"],
    # Two reductions are equally frequent, so the first rule runs.
    ["s: x { @log << 1 } | error B { @log << 2 }\nx: '<' B y { @log << 3 } | y B { @log << 4 } | B { @log << 5 }\n" \
     "y: x { @log << 6 }", "B A", "5 EA 1"],
    # A nonassociative conflict rejects its token without a reduction.
    ["s: x { @log << 1 } | error C { @log << 2 }\nx: x '<' x { @log << 3 } | A { @log << 4 }", "A < A < C", "4 4 E< 2"],
    ["s: x { @log << 1 } | error C { @log << 2 }\nx: x '<' x { @log << 3 } | A { @log << 4 }", "A < A A", "4 4 EA 3 1"]
  ].freeze

  def test_a_state_reduces_before_the_recovery
    CASES.each do |rules, input, expected|
      %i[plain compact].each { |table| assert_equal expected, log(rules, input, table), [rules, input, table].inspect }
    end
  end

  private

  def log(rules, input, table)
    source = "class P\nprechigh\nnonassoc '<'\npreclow\nrule\n#{rules}\nend\n---- inner\n" \
             "def initialize(tokens) = (@log = []; @tokens = tokens)\ndef next_token = @tokens.shift\n" \
             "def on_error(_token, value, _values) = @log << \"E\#{value}\"\ndef log = (do_parse; @log.join(' '))\n"
    grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "r.y").parse).normalize
    code = Ibex::Codegen::Ruby.new(Ibex::LALR::Builder.new(grammar).build, table: table).generate
    namespace = Module.new
    namespace.module_eval(code, "r.rb", 1)
    namespace.const_get(:P).new(input.split.map { |name| [name == "<" ? name : name.to_sym, name] }).log
  end
end
