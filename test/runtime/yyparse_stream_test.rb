# frozen_string_literal: true

require_relative "../test_helper"

class YyparseStreamTest < Minitest::Test
  SOURCE = <<~GRAMMAR
    class StreamParser
    rule
    list: item | list item { result = val[0] + val[1] }
    item: N ';' { log << [:reduce, val[0]]; result = val[0] }
    end
    ---- inner
    attr_reader :log
    def initialize = @log = []
    def parse(source) = yyparse(source, :each_token)
  GRAMMAR

  # Yields tokens and records when the parser asks for each one.
  Source = Struct.new(:log, :tokens, :failure) do
    def each_token
      tokens.each do |token|
        log << [:read, token&.first]
        yield token
      end
      raise failure if failure
    end
  end

  def test_actions_run_between_the_tokens_that_need_them
    each_parser do |parser|
      assert_equal 3, parse(parser, [[:N, 1], [";", ";"], [:N, 2], [";", ";"], [false, nil]])
      assert_equal [%i[read N], [:read, ";"], [:reduce, 1], %i[read N], [:read, ";"], [:reduce, 2], [:read, false]],
                   parser.log
    end
  end

  def test_the_end_of_the_method_ends_the_input
    each_parser do |parser|
      assert_equal 1, parse(parser, [[:N, 1], [";", ";"]])
      assert_equal 1, parse(parser, [[:N, 1], [";", ";"], nil, [:N, 2]])
      assert_equal 1, parse(parser, [[:N, 1], [";", ";"]], StopIteration)
      assert_raises(Ibex::Runtime::ParseError) { parse(parser, []) }
    end
  end

  def test_a_token_can_be_yielded_as_separate_arguments
    each_parser do |parser|
      tokens = [[:N, 1], [";", ";"], [:N, 2], [";", ";"], [false, nil]]
      separate = Enumerator.new { |yielder| tokens.each { |token| yielder.yield(*token) } }

      assert_equal 3, parser.yyparse(separate, :each)
      assert_equal 3, parser.yyparse(tokens, :each_with_index)
    end
  end

  def test_an_error_in_the_method_leaves_the_parser_usable
    each_parser do |parser|
      assert_raises(IOError) { parse(parser, [[:N, 1]], IOError) }
      assert_equal 1, parse(parser, [[:N, 1], [";", ";"]])
    end
  end

  private

  def parse(parser, tokens, failure = nil) = parser.parse(Source.new(parser.log, tokens, failure))

  def each_parser
    grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(SOURCE, file: "stream.y").parse).normalize
    automaton = Ibex::LALR::Builder.new(grammar).build
    %i[plain compact].each do |table|
      namespace = Module.new
      namespace.module_eval(Ibex::Codegen::Ruby.new(automaton, table: table).generate)
      yield namespace.const_get(:StreamParser).new
    end
  end
end
