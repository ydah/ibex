# frozen_string_literal: true

require_relative "../test_helper"

class LateHooksTest < Minitest::Test
  HOOKS = %i[on_shift on_shift_location on_reduce on_reduce_location token_to_str].freeze
  TOKENS = [:A, ",", :A, ",", :A, ",", :A].freeze
  GRAMMARS = {
    plain: "start: item { result = [val[0]] } | start ',' item { result = val[0] + [val[2]] }\nitem: A",
    locations: "start: item { result = [@1] } | start ',' item { result = val[0] + [@3] }\nitem: A"
  }.freeze

  def test_every_way_of_adding_a_hook_during_a_parse_applies_from_the_next_token
    GRAMMARS.each_value do |rules|
      parser_class = build(rules)
      HOOKS.product(%i[pull push], [0, 3, 6]).each do |hook, driver, position|
        singleton = record(parser_class, hook, driver, position, :singleton)

        refute_empty singleton.last
        %i[extend prepend].each do |way|
          assert_equal singleton, record(parser_class, hook, driver, position, way),
                       [hook, driver, position, way].inspect
        end
      end
    end
  end

  def test_push_waits_for_the_next_token_after_an_action_adds_a_hook
    parser = build("start: A { define_singleton_method(:on_shift) { |*| nil }; result = 1 } | start A").new

    assert_equal :need_more, parser.push(:A)
    assert_equal :need_more, parser.push(:A)
    assert_equal 1, parser.finish
  end

  private

  def record(parser_class, hook, driver, position, way)
    parser = parser_class.new
    calls = []
    add = ->(index) { add_hook(parser, hook, way, calls) if index == position }
    [driver == :push ? push_tokens(parser, add) : pull_tokens(parser, add), calls]
  end

  def push_tokens(parser, add)
    TOKENS.each_with_index do |token, index|
      add.call(index)
      parser.push(token, index)
    end
    parser.finish
  end

  def pull_tokens(parser, add)
    index = -1
    parser.define_singleton_method(:next_token) do
      add.call(index += 1)
      [TOKENS[index], index]
    end
    parser.do_parse
  end

  def add_hook(parser, hook, way, calls)
    layer = Module.new { define_method(hook) { |*values| super(*values).tap { calls << values } } }
    case way
    when :singleton then parser.define_singleton_method(hook) { |*values| super(*values).tap { calls << values } }
    when :extend then parser.extend(layer)
    else parser.singleton_class.prepend(layer)
    end
  end

  def build(rules)
    ast = Ibex::Frontend::Parser.new("class P\nrule\n#{rules}\nend\n", file: "hooks.y").parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
    container = Module.new
    container.module_eval(Ibex::Codegen::Ruby.new(automaton, table: :compact).generate)
    container.const_get(:P)
  end
end
