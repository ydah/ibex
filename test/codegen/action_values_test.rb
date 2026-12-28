# frozen_string_literal: true

require_relative "../test_helper"

class ActionValuesTest < Minitest::Test
  ACTIONS = {
    "result = val[-1]" => ->(val) { val[-1] },
    "result = [val[0], val[-1]]" => ->(val) { [val[0], val[-1]] },
    "result = val [0]" => ->(val) { val[0] },
    "i = 0; result = val[i]" => ->(val) { val[0] },
    "result = val[0..1]" => ->(val) { val[0..1] },
    "result = val[0, 2]" => ->(val) { val[0, 2] },
    "result = val[9]" => ->(_val) {},
    "result = \"\#{val[0]} \#{val[-1]}\"" => ->(val) { "#{val[0]} #{val[-1]}" },
    "result = [:val, val[0]]" => ->(val) { [:val, val[0]] },
    "result = [val[0]].map { |val| [val, 1] }" => ->(val) { [[val[0], 1]] },
    "val = val.reverse; result = val[0]" => ->(val) { val[-1] },
    "a, = val; result = a" => ->(val) { val[0] },
    "a, b = val; result = [b, a]" => ->(val) { [val[1], val[0]] },
    "result = (a, b = val)" => ->(val) { val },
    'result = eval("val[0]")' => ->(val) { val[0] },
    "result = binding.local_variable_get('val')" => ->(val) { val },
    "val[0].then { |first| result = [first, 'x'] }" => ->(val) { [val[0], "x"] },
    "result = 'val[0]'" => ->(_val) { "val[0]" },
    "v0 = 5; result = [v0, val[0]]" => ->(val) { [5, val[0]] },
    "v0 = 'x'; result = [v0, val[0]]" => ->(val) { ["x", val[0]] },
    "result = [self&.val[0], 'x']" => ->(_val) { [:method, "x"] },
    "result = [self. val[0], 'x']" => ->(_val) { [:method, "x"] },
    "result = [_values, @1]" => ->(_val) { [[], nil] },
    "result = val[0]?val[0]:1" => ->(val) { val[0] },
    "result = [true ?val[0]:1, 'x']" => ->(val) { [val[0], "x"] },
    "result = 5 if val[0]and true" => ->(_val) { 5 },
    "if val[0]then result = 5 end" => ->(_val) { 5 },
    'result = "#{val[0]?1:2}"' => ->(_val) { "1" }, # rubocop:disable Lint/InterpolationCheck
    "result = 5 if @$and nil" => ->(val) { val[0] },
    "case { val: [9] }\nin {val:} then result = val[0]\nend" => ->(_val) { 9 },
    "case { v0: 9 }\nin {v0:} then result = val[0]\nend" => ->(val) { val[0] },
    "/(?<val>x)/ =~ 'xy'; result = val[0]" => ->(_val) { "x" },
    "/(?<v0>x)/ =~ 'xy'; result = val[0]" => ->(val) { val[0] }
  }.freeze
  SHORTHANDS = {
    "result = {val:}" => ->(val) { { val: val } },
    "result = [{val:}, val[0]]" => ->(val) { [{ val: val }, val[0]] }
  }.freeze
  CHANGES = [
    "val[0] = :changed", "val[0]; val.clear", "result = 'x'; val.clear", "list = val; list.clear", "[val].first.clear"
  ].freeze

  def test_each_way_to_read_the_values_gives_the_values_of_the_rule
    actions = RUBY_VERSION >= "3.1" ? ACTIONS.merge(SHORTHANDS) : ACTIONS
    actions.each do |action, expected|
      [1, 2, 4, 5].each do |length|
        values = Array.new(length) { |index| [index, "value"] }

        assert_equal [expected.call(values)], [parse(action, values)], "#{action} with #{length} symbols"
      end
    end
  end

  def test_a_named_reference_can_have_the_name_of_a_generated_argument
    assert_equal 1, parser("A A:v0", "result = val[0]", [1, 2]).do_parse
    assert_equal [2, 1], parser("A A:v0", "result = [v0, val[0]]", [1, 2]).do_parse
  end

  def test_a_hook_installed_by_the_action_receives_the_values_before_the_action_changed_them
    CHANGES.each do |action|
      [1, 2, 4, 5].each do |length|
        values = Array.new(length) { |index| "value#{index}" }
        parser = parser(rule(length), "record_reductions; #{action}", values)
        parser.do_parse

        assert_equal [values], parser.reductions, "#{action} with #{length} symbols"
      end
    end
  end

  private

  def parse(action, values)
    parser(rule(values.length), action, values).do_parse
  end

  def rule(length)
    (["A"] * length).join(" ")
  end

  def parser(symbols, action, values)
    source = <<~GRAMMAR
      class ActionValuesParser
      rule
      start: #{symbols} {#{action}}
      end
      ---- inner
      attr_writer :tokens
      attr_reader :reductions
      def next_token = @tokens.shift
      def val = [:method]
      def record_reductions
        @reductions = []
        define_singleton_method(:on_reduce) { |_id, values, _result| @reductions << values.dup }
      end
    GRAMMAR
    ast = Ibex::Frontend::Parser.new(source, file: "values.y", mode: :extended).parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast, mode: :extended).normalize).build
    namespace = Module.new
    namespace.module_eval(Ibex::Codegen::Ruby.new(automaton).generate, "values.rb", 1)
    namespace.const_get(:ActionValuesParser).new.tap do |parser|
      parser.tokens = values.map { |value| [:A, value] }
    end
  end
end
