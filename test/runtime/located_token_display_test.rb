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

  private

  def build(rules)
    ast = Ibex::Frontend::Parser.new("class P\nrule\n#{rules}\nend\n", file: "display.y").parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
    container = Module.new
    container.module_eval(Ibex::Codegen::Ruby.new(automaton, table: :compact).generate)
    container.const_get(:P)
  end
end
