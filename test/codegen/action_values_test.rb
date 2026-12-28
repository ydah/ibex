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
    "result = binding.local_variable_get('val')" => ->(val) { val }
  }.freeze

  def test_each_way_to_read_the_values_gives_the_values_of_the_rule
    ACTIONS.each do |action, expected|
      [1, 2, 4, 5].each do |length|
        values = Array.new(length) { |index| [index, "value"] }

        assert_equal [expected.call(values)], [parse(action, values)], "#{action} with #{length} symbols"
      end
    end
  end

  private

  def parse(action, values)
    source = <<~GRAMMAR
      class ActionValuesParser
      rule
      start: #{(['A'] * values.length).join(' ')} { #{action} }
      end
      ---- inner
      attr_writer :tokens
      def next_token = @tokens.shift
    GRAMMAR
    ast = Ibex::Frontend::Parser.new(source, file: "values.y").parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
    namespace = Module.new
    namespace.module_eval(Ibex::Codegen::Ruby.new(automaton).generate, "values.rb", 1)
    parser = namespace.const_get(:ActionValuesParser).new
    parser.tokens = values.map { |value| [:A, value] }
    parser.do_parse
  end
end
