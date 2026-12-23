# frozen_string_literal: true

require_relative "../test_helper"

class DefaultReductionsCodegenTest < Minitest::Test
  def test_plain_and_compact_parsers_run_only_unconditional_reductions_before_errors
    %i[plain compact].each do |table|
      parser_class = generate_parser(default_reduction_source, "DefaultReductionParser", table)
      assert(parser_class::PARSER_TABLES.fetch(:default_actions).compact.any?)

      parser = parser_class.new
      error = assert_raises(Ibex::ParseError) { parser.parse_tokens([%i[A a], %i[BAD bad]]) }
      assert_includes error.message, "expected $eof, A, B, C"
      assert_equal [3, 2], parser.reductions

      parser = parser_class.new
      assert_raises(Ibex::ParseError) { parser.parse_tokens([%i[A a], %i[UNKNOWN bad]]) }
      assert_equal [3, 2], parser.reductions
      assert_equal %i[a b c], parser_class.new.parse_tokens([%i[A a], %i[B b], %i[C c]])
    end
  end

  def test_plain_and_compact_defaults_preserve_error_recovery
    %i[plain compact].each do |table|
      parser_class = generate_parser(default_recovery_source, "DefaultRecoveryParser", table)
      assert(parser_class::PARSER_TABLES.fetch(:default_actions).compact.any?)

      parser = parser_class.new
      tokens = [%i[BAD bad], [";", nil], %i[A a], [";", nil]]
      assert_equal %i[error a], parser.parse_tokens(tokens)
      assert_equal ["BAD"], parser.errors
    end
  end

  def test_plain_and_compact_parsers_reject_integer_and_object_unknown_tokens
    %i[plain compact].each do |table|
      parser_class = generate_parser(default_reduction_source, "DefaultReductionParser", table)

      [8, Object.new].each do |external_token|
        parser = parser_class.new
        assert_raises(Ibex::ParseError) { parser.parse_tokens([[external_token, :bogus]]) }
        assert_empty parser.reductions
      end
    end
  end

  def test_long_inputs_cross_the_compact_driver_call_boundary
    source = <<~GRAMMAR
      class LongInputParser
      token A BAD ';'
      rule
      list: { result = 0 } | list A { result = val[0] + 1 } | list error ';' { @errors << val[1] }
      end
      ---- inner
      attr_reader :errors
      def parse_tokens(tokens) = (@errors = []; @tokens = tokens.each; do_parse)
      def next_token = @tokens.next
      def on_error(*) = nil
    GRAMMAR
    parsers = %i[plain compact].map { |table| generate_parser(source, "LongInputParser", table) }
    [499, 500, 501, 1_700].product(parsers) do |length, parser_class|
      tokens = Array.new(length) { |index| [:A, index] }
      assert_equal length, parser_class.new.parse_tokens(tokens)

      parser = parser_class.new
      assert_equal length + 1, parser.parse_tokens([*tokens, %i[BAD bad], [";", nil], [:A, 0]])
      assert_equal [:bad], parser.errors
    end
  end

  def test_plain_and_compact_drivers_agree_on_hooks_locations_and_recovery
    classes = %i[plain compact].map { |table| generate_parser(observed_source, "ObservedParser", table) }
    random = Random.new(20)
    600.times do
      tokens = Array.new(random.rand(0..9)) do |index|
        type = [:A, :A, :B, ";", ";", :STOP, :FAIL, :LONE, :UNKNOWN].sample(random: random)
        [type, "#{type}#{index}", ({ line: 1, column: index } if random.rand(4).positive?)]
      end
      plain, compact = classes.map { |parser_class| parser_class.new.observe(tokens) }
      assert_equal plain, compact, tokens.inspect
      refute_empty plain
    end
  end

  def test_plain_and_compact_parsers_reject_declared_tokens_without_table_actions
    source = <<~GRAMMAR
      class UnusedTokenParser
      token A ';' UNUSED
      rule
      start: ';' tail | start A
      tail: { result = 1 } | A ';'
      end
      ---- inner
      def parse_tokens(tokens) = (@tokens = tokens; do_parse)
      def next_token = @tokens.shift
    GRAMMAR
    %i[plain compact].each do |table|
      parser_class = generate_parser(source, "UnusedTokenParser", table)

      [[], [";"], [";", :A], [";", :A, ";"]].each do |prefix|
        tokens = [*prefix, :UNUSED].map { |token| [token, token] }
        error = assert_raises(Ibex::ParseError) { parser_class.new.parse_tokens(tokens) }
        assert_includes error.message, "unexpected UNUSED"
      end
    end
  end

  private

  def generate_parser(source, class_name, table)
    ast = Ibex::Frontend::Parser.new(source, file: "default_reductions.y").parse
    grammar = Ibex::Normalizer.new(ast).normalize
    automaton = Ibex::LALR::Builder.new(grammar).build
    generated = Ibex::Codegen::Ruby.new(automaton, table: table).generate
    container = Module.new
    container.module_eval(generated, "default_reductions.rb")
    container.const_get(class_name)
  end

  def default_reduction_source
    <<~GRAMMAR
      class DefaultReductionParser
      token A B C BAD
      rule
      start: list { result = val[0] }
      list: list item { result = val[0] + [val[1]] }
          | item { result = [val[0]] }
      item: A { result = val[0] }
          | B { result = val[0] }
          | C { result = val[0] }
      end
      ---- inner
      attr_reader :reductions
      def initialize = (super; @reductions = [])
      def parse_tokens(tokens) = (@tokens = tokens; do_parse)
      def next_token = @tokens.shift
      def on_reduce(production_id, _values, _result) = @reductions << production_id
    GRAMMAR
  end

  def observed_source
    <<~GRAMMAR
      class ObservedParser
      token A B ';' STOP FAIL LONE
      rule
      list: { note(:empty, @$) } | list item ';' { note(:list, @2, val[1]); result = val[1] }
          | list error ';' { note(:error, @2, val) }
      item: A { note(:a, loc(1), result_loc.to_h) } | A opt B { result = [val[0], val[2], @3] }
          | STOP { yyaccept } | FAIL { yyerror } | item B A B A { note(:long, @5, val) }
      opt: { note(:opt, result_loc) }
      end
      ---- inner
      def observe(tokens)
        @log = []
        @tokens = tokens.dup
        note(:result, nil, do_parse)
        @log
      rescue Ibex::ParseError => e
        note(:raised, nil, e.message)
        @log
      end
      def note(name, location, value = nil)
        @log << [name, location.respond_to?(:to_h) ? location.to_h : location, value.dup]
      end
      def next_token = @tokens.shift
      def on_error(token, value, stack) = (super if value.to_s.end_with?("7"); note(token, nil, [value, stack.dup]))
      def on_shift_location(token, value, state, location) = note(:shift, location, [token, value, state])
      def on_reduce_location(id, values, result, locations, location)
        note(:reduce, location, [id, values.dup, result, locations.map { |entry| entry&.to_h }])
      end
    GRAMMAR
  end

  def default_recovery_source
    <<~GRAMMAR
      class DefaultRecoveryParser
      token A B C D E BAD ';'
      rule
      start: statements { result = val[0] }
      statements: statements statement { result = val[0] + [val[1]] }
                | statement { result = [val[0]] }
      statement: A ';' { result = :a }
               | B ';' { result = :b }
               | C ';' { result = :c }
               | D ';' { result = :d }
               | E ';' { result = :e }
               | error ';' { result = :error }
      end
      ---- inner
      attr_reader :errors
      def initialize = (super; @errors = [])
      def parse_tokens(tokens) = (@tokens = tokens; do_parse)
      def next_token = @tokens.shift
      def on_error(token_id, _value, _stack) = @errors << token_to_str(token_id)
    GRAMMAR
  end
end
