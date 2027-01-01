# frozen_string_literal: true

require_relative "../test_helper"

class LocatedTokenDisplayTest < Minitest::Test
  def test_an_override_installed_while_a_located_token_is_read_applies_to_that_token
    ["", "{ result = [val[0], @1] }"].each do |action|
      parser = build("start: A B #{action}").new
      calls = []
      tokens = [[:A, 1, { line: 1 }], [:B, 2, { line: 2 }], nil]
      parser.define_singleton_method(:next_token) do
        define_singleton_method(:token_to_str) { |id| super(id).tap { |name| calls << name } } if tokens.length == 2
        tokens.shift
      end
      parser.do_parse

      assert_includes calls, "B"
      refute_includes calls, "A"
    end
  end

  def test_a_long_located_input_without_hooks_stops_looking_up_token_names
    parser = build("start: A { result = [@1] } | start A { result = val[0] << @2 }").new
    names = 0
    parser.define_singleton_method(:materialize_lookahead_token_display!) { super().tap { names += 1 } }
    locations = Array.new(1000) { |index| { line: index + 1 } }
    tokens = locations.map { |location| [:A, 1, location] }
    parser.define_singleton_method(:next_token) { tokens.shift }

    assert_equal locations, parser.do_parse
    assert_operator names, :<, 200
  end

  def test_an_override_installed_late_in_a_long_located_input_applies_from_the_next_token
    parser = build("start: A { result = [@1] } | start A { result = val[0] << @2 }").new
    shifts = []
    tokens = Array.new(200) { |index| [:A, index, { line: index + 1 }] }
    parser.define_singleton_method(:next_token) do
      define_singleton_method(:on_shift) { |_id, value, _state| shifts << value } if tokens.length == 50
      tokens.shift
    end
    parser.do_parse

    assert_equal (150..199).to_a, shifts
  end

  private

  def build(rules)
    ast = Ibex::Frontend::Parser.new("class P\nrule\n#{rules}\nend\n", file: "display.y").parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
    container = Module.new
    container.module_eval(Ibex::Codegen::Ruby.new(automaton, table: :compact).generate)
    container.const_get(:P)
  end
end
