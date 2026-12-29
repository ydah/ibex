# frozen_string_literal: true

require_relative "../test_helper"

class RuntimeSyncRecoveryValuesTest < Minitest::Test
  INNER = <<~GRAMMAR
    end
    ---- inner
    attr_reader :errors, :recoveries
    def initialize = (super; @errors = []; @recoveries = [])
    def parse_tokens(tokens) = (@tokens = tokens; do_parse)
    def next_token = @tokens.shift
    def on_error(_token_id, value, _stack) = @errors << value
    def on_error_recover(_token_id, value, _stack) = @recoveries << value
  GRAMMAR
  CALL = <<~GRAMMAR + INNER
    class CallParser
    pragma extended
    token NAME BAD
    %recover sync: ';'
    rule
    call: NAME arguments ';' { result = [val[0], val[1], loc(1), loc(3)] }
    arguments: { result = :no_arguments } | '(' NAME ')' { result = [val[1]] }
  GRAMMAR
  ITEMS = <<~GRAMMAR + INNER
    class ItemsParser
    pragma extended
    token ITEM BAD
    %recover sync: ';'
    rule
    items: items item | item
    item: ITEM ';'
  GRAMMAR

  def test_values_and_locations_of_popped_states_are_not_used
    parser = parser(CALL)
    events = []
    parser.observe { |event| events << event.type }
    result = parser.parse_tokens(
      [[:NAME, "f", "L1"], ["(", nil, "L2"], [:NAME, "x", "L3"], [:BAD, nil, "L4"], [";", ";", "L5"]]
    )

    assert_equal ["f", :no_arguments, "L1", "L5"], result
    assert_equal 1, events.count(:recover)
  end

  def test_the_input_may_end_before_a_sync_token
    parser = parser(ITEMS)

    assert_nil parser.parse_tokens([%i[ITEM first], %i[BAD bad]])
    assert_equal [:bad], parser.errors
    assert_empty parser.recoveries
  end

  # No state of the stack accepts `;` before the first ITEM.
  def test_a_sync_token_that_no_state_accepts_is_discarded
    [[";"], [";", :ITEM, ";"], [:BAD, ";", ";"]].each do |tokens|
      parser = parser(ITEMS)

      assert_nil parser.parse_tokens(tokens.map { |token| [token, token] }), tokens.inspect
      assert_equal tokens.first(1), parser.errors
      assert_empty parser.recoveries
    end
  end

  def test_an_error_right_after_recovery_is_not_reported_again
    parser = parser(ITEMS)
    parser.parse_tokens(
      [%i[ITEM one], %i[BAD a], [";", nil], %i[BAD b], %i[ITEM two], [";", nil], %i[ITEM three], [";", nil], %i[BAD c]]
    )

    assert_equal %i[a c], parser.errors
  end

  private

  def parser(source)
    ast = Ibex::Frontend::Parser.new(source, file: "recovery.y").parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
    namespace = Module.new
    namespace.module_eval(Ibex::Codegen::Ruby.new(automaton).generate, "recovery.rb", 1)
    namespace.const_get(automaton.grammar.class_name).new
  end
end
