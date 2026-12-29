# frozen_string_literal: true

require_relative "../test_helper"
require "stringio"

# Calls each public method of a parser first, and at the wrong time.
class ParserEntryPointsTest < Minitest::Test
  Runtime = Ibex::Runtime
  SOURCE = <<~GRAMMAR
    class EntryPointsParser
    pragma extended
    token A B C
    rule
    s: A:x B { result = [val, probe] }
    end
    ---- inner
    attr_accessor :input, :probe_action
    def next_token = @input.shift
    def probe = @probe_action && instance_exec(&@probe_action)
  GRAMMAR
  LIMITS = Runtime::ResourceLimits.new(max_stack_depth: 50)
  # The first call of a parser and its result.
  CALLS = {
    yydebug: [[], false], "yydebug=": [[true], true], "yydebug_output=": [[$stderr], $stderr],
    repair_policy: [[], nil], "repair_policy=": [[nil], nil], resource_limits: [[], Runtime::ResourceLimits],
    "resource_limits=": [[LIMITS], LIMITS], syntax_root: [[], nil], reset_push: [[], nil],
    push: [[:A, 1], :need_more], finish: [[], Runtime::ParseError], expected_tokens: [[], []],
    expected_tokens_exact: [[], []], "trace_value_printer=": [[nil], nil],
    observe: [[], Runtime::Observation::Subscription], loc: [[1], Runtime::ParseError],
    result_loc: [[], Runtime::ParseError], yyerrok: [[], nil]
  }.freeze

  def test_every_method_works_before_a_parse_and_without_super
    without_super = Class.new(parser_class) { def initialize; end } # rubocop:disable Lint/MissingSuper, Style/RedundantInitialize
    [parser_class, without_super].product(CALLS.to_a) do |type, (name, (arguments, expected))|
      parser = type.new
      actual = begin
        parser.public_send(name, *arguments) { nil }
      rescue Runtime::ParseError => e
        e
      end
      assert_operator expected, :===, actual, name

      parser.yydebug = false
      parser.reset_push
      assert_equal [[1, 2], nil], parse(parser), name
    end
  end

  def test_a_location_is_available_only_for_a_value_of_the_action
    { 1 => :first, 2 => :second, "x" => :first, x: :first }.each do |reference, location|
      assert_equal location, probe { loc(reference) }.last
    end
    { 0 => "location index must be positive", -1 => "location index must be positive",
      3 => "location index 3 is outside the RHS", y: "unknown named location :y" }.each do |reference, message|
      error = assert_raises(ArgumentError) { probe { loc(reference) } }
      assert_equal message, error.message
    end
    span = probe { result_loc }.last
    assert_equal %i[first second], [span.start, span.finish]

    parser = parser_class.new
    parse(parser)
    { loc: [1], result_loc: [] }.each do |name, arguments|
      error = assert_raises(Runtime::ParseError) { parser.public_send(name, *arguments) }
      assert_equal "(runtime):1:1: #{name} is only available inside a semantic action", error.message
    end
  end

  # The action reads the location in another method, so the generated parser cannot see that it needs one.
  def test_a_parser_without_locations_has_empty_locations_in_every_driver
    [0, 1, 2, 4, 5].product(["result = where", "result = val && where"], %i[compact plain]) do |length, code, table|
      type = load_parser(<<~GRAMMAR, table: table)
        class EntryPointsParser
        pragma extended
        rule
        s: #{Array.new(length) { |index| "A:x#{index}" }.join(' ')} { #{code} }
        end
        ---- inner
        attr_accessor :input
        def next_token = @input.shift
        def where = [*1..5, :x0, :x4].map { |name| loc(name) rescue $!.message } << result_loc
      GRAMMAR
      expected = [1, 2, 3, 4, 5].map { |index| "location index #{index} is outside the RHS" if index > length }
      expected += [0, 4].map { |index| "unknown named location :x#{index}" if index >= length }
      results = [false, true].map do |debug|
        parser = type.new
        parser.yydebug_output = StringIO.new
        parser.yydebug = debug
        parser.input = [*Array.new(length) { [:A, 1] }, nil]
        parser.do_parse
      end
      pushed = type.new
      length.times { pushed.push(:A, 1) }
      [*results, pushed.finish].each { |result| assert_equal expected, result.first(7), "#{length} #{code} #{table}" }
      assert_nil results.first.last
    end
  end

  def test_settings_reject_another_type
    { "trace_value_printer=": "trace value printer must respond to call or be nil",
      "resource_limits=": "resource_limits must be an Ibex::Runtime::ResourceLimits",
      "repair_policy=": "repair_policy must be an Ibex::Runtime::RepairPolicy or nil" }.each do |name, message|
      error = assert_raises(ArgumentError) { parser_class.new.public_send(name, 1) }
      assert_equal message, error.message
    end
  end

  # With a repair policy the parser keeps the tokens that it has not used yet.
  def test_a_reset_forgets_the_tokens_of_the_session
    [nil, Runtime::RepairPolicy.new].product([[], [:A], %i[A C], %i[A B]]) do |policy, tokens|
      parser = parser_class.new
      parser.repair_policy = policy
      begin
        tokens.each { |token| parser.push(token, 0, :old) }
      rescue Runtime::ParseError
        assert_includes tokens, :C
      end
      assert_nil parser.reset_push
      assert_empty parser.expected_tokens

      parser.probe_action = -> { [loc(1), loc(2)] }
      assert_equal :need_more, parser.push(:A, 1)
      parser.push(:B, 2)
      assert_equal [[1, 2], [nil, nil]], parser.finish
      assert_equal [[1, 2], %i[first second]], parse(parser)
    end
  end

  private

  def probe(&action)
    parser = parser_class.new
    parser.probe_action = action
    parse(parser)
  end

  def parse(parser)
    parser.input = [[:A, 1, :first], [:B, 2, :second], nil]
    parser.do_parse
  end

  def parser_class
    @parser_class ||= load_parser(SOURCE)
  end

  def load_parser(source, **options)
    ast = Ibex::Frontend::Parser.new(source, file: "entry_points.y").parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
    namespace = Module.new
    namespace.module_eval(Ibex::Codegen::Ruby.new(automaton, **options).generate, "entry_points.rb")
    namespace.const_get(:EntryPointsParser)
  end
end
