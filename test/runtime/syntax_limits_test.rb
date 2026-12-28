# frozen_string_literal: true

require_relative "../test_helper"

class SyntaxLimitsTest < Minitest::Test
  LIMITS = Ibex::Runtime::SyntaxSessionLimits
  LIMIT_ERROR = Ibex::Runtime::SyntaxSessionResourceLimitError
  GRAMMAR = <<~GRAMMAR
    class LimitedParser
    pragma cst
    token NUM PLUS
    lexer
      skip /[[:space:]]+/
      NUM /[0-9]+/
      PLUS '+'
    end
    rule
    start: NUM PLUS NUM
    end
  GRAMMAR

  def test_limits_must_be_integers_in_range
    { max_source_bytes: [0, -1, 1.5, nil], max_edits_per_operation: [0, "1"], max_inserted_bytes: [-1, 1.5] }
      .each do |name, values|
        values.each { |value| assert_raises(ArgumentError, "#{name}: #{value.inspect}") { LIMITS.new(name => value) } }
      end
    assert_equal 0, LIMITS.new(max_inserted_bytes: 0).max_inserted_bytes
  end

  def test_an_operation_at_the_limit_succeeds_and_one_above_it_reports_both_numbers
    session = session("1+2", max_source_bytes: 4, max_edits_per_operation: 1, max_inserted_bytes: 2)

    assert_equal "1+23", session.apply_edits([edit(3, "3")]).syntax_root.to_source
    assert_limit(:source_bytes, 4, 5) { session.apply_edits([edit(4, "4")]) }
    assert_limit(:inserted_bytes, 2, 3) { session.apply_edits([edit(4, "456")]) }
    assert_limit(:edits_per_operation, 1, 2) { session.apply_edits([edit(0, "1"), edit(4, "4")]) }
    assert_equal "1+23", session.source_text.text
  end

  def test_a_repair_may_not_exceed_the_limits_of_its_session
    assert_equal "1 +2", session("1 2", max_source_bytes: 4).repair(token_text: { "PLUS" => "+" }).updated_source.text
    assert_limit(:source_bytes, 3, 4) { session("1 2", max_source_bytes: 3).repair(token_text: { "PLUS" => "+" }) }
  end

  def test_unusable_arguments_are_rejected
    parser_class = generate
    profile = { execution_profile: :trusted_application_code }

    assert_raises(ArgumentError) { parser_class.syntax_session(12, **profile) }
    assert_raises(ArgumentError) { parser_class.syntax_session("1+2", limits: {}, **profile) }
    assert_raises(ArgumentError) { parser_class.syntax_session("1+2", cancellation: true, **profile) }
    session = parser_class.syntax_session("1+2", **profile)
    assert_raises(ArgumentError) { session.apply_edits(nil) }
    [{ PLUS: "+" }, { "PLUS" => "" }, { "PLUS" => 1 }, []].each do |token_text|
      assert_raises(ArgumentError, token_text.inspect) { session.repair(token_text: token_text) }
    end
  end

  private

  def assert_limit(resource, limit, observed, &block)
    error = assert_raises(LIMIT_ERROR, &block)
    assert_equal [resource, limit, observed], [error.resource, error.limit, error.observed]
  end

  def edit(start, text) = Ibex::Runtime::CST::TextEdit.new(start: start, delete_length: 0, insert_text: text)

  def session(source, **limits)
    generate.syntax_session(source, execution_profile: :trusted_application_code, limits: LIMITS.new(**limits))
  end

  def generate
    ast = Ibex::Frontend::Parser.new(GRAMMAR, file: "limits.y", mode: :extended).parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast, mode: :extended).normalize).build
    namespace = Module.new
    namespace.module_eval(Ibex::Codegen::Ruby.new(automaton).generate, "limits.rb", 1)
    namespace.const_get(:LimitedParser)
  end
end
