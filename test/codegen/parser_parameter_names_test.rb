# frozen_string_literal: true

require_relative "../test_helper"

# A parameter becomes a local of each action and an instance variable of the parser, which has its own variables.
class ParserParameterNamesTest < Minitest::Test
  SIGNATURES = File.expand_path("../../sig/ibex/runtime", __dir__)
  LEXER = "lexer\n  A /a/\nend\n"

  def test_names_that_the_parser_uses_are_rejected
    [*parser_state, "val", "result", "_values", "_ibex_locations"].each do |name|
      assert_equal "p.y:3:1: %param name #{name.inspect} is used by the generated parser", rejection(name), name
    end
  end

  def test_names_that_the_lexer_uses_are_rejected_only_with_a_lexer
    names = File.read(File.join(SIGNATURES, "generated_lexer.rbs")).scan(/^\s*@(\w+):/).flatten
    refute_empty names
    names.each do |name|
      assert_includes rejection(name, LEXER).to_s, "is used by the generated parser", name
      assert_nil rejection(name)
    end
  end

  def test_other_names_reach_the_actions_and_the_instance_variables
    %w[source lexer context tokens value v0 v1 state token location].each do |name|
      parser = parser_class(name).new(name.to_sym => "given")
      input = [[:A, 1], [:A, 2], nil]
      parser.define_singleton_method(:next_token) { input.shift }

      assert_equal ["given", 1, 2, "given"], parser.do_parse, name
    end
  end

  def test_a_parameter_does_not_replace_a_value_in_an_action_that_ignores_it
    cases = { "[val[0], val[1]]" => [1, 2], "[val[1], other]" => [2, 3] }
    cases.to_a.product([true, false]).each do |(code, expected), line_convert|
      declarations = "%param v1\n%param other\n"
      parser = parser_class("v0", declarations, "{ result = #{code} }", line_convert: line_convert)
               .new(v0: 0, v1: 0, other: 3)
      input = [[:A, 1], [:A, 2], nil]
      parser.define_singleton_method(:next_token) { input.shift }

      assert_equal expected, parser.do_parse, "#{code} #{line_convert}"
    end
  end

  def test_a_printer_shows_the_value_when_a_parameter_is_named_value
    parser = parser_class("value", "%printer A { \"<\#{value} \#{@value}>\" }\n").new(value: "given")
    input = [[:A, 1], [:A, 2], nil]
    parser.define_singleton_method(:next_token) { input.shift }
    parser.yydebug = true
    output = StringIO.new
    parser.yydebug_output = output

    assert_equal ["given", 1, 2, "given"], parser.do_parse
    assert_includes output.string, "<1 given>"
  end

  private

  def parser_state
    declared = File.read(File.join(SIGNATURES, "parser.rbs"))[/^    class Parser\n.*?^    end$/m].scan(/^\s*@(\w+):/)
    parser = parser_class("context").new(context: 1)
    input = [[:A, 1], nil]
    parser.define_singleton_method(:next_token) { input.shift }
    assert_raises(Ibex::Runtime::ParseError) { parser.do_parse }
    names = declared.flatten | parser.instance_variables.map { |name| name.to_s.delete_prefix("@") }
    names - ["context"]
  end

  def rejection(name, lexer = "")
    grammar(name, lexer)
    nil
  rescue Ibex::Error => e
    e.message
  end

  def parser_class(name, declarations = "", *action, **options)
    namespace = Module.new
    automaton = Ibex::LALR::Builder.new(grammar(name, declarations, *action)).build
    namespace.module_eval(Ibex::Codegen::Ruby.new(automaton, **options).generate)
    namespace.const_get(:P)
  end

  def grammar(name, lexer = "", action = "{ result = [#{name}, *val, @#{name}] }")
    source = "class P\npragma extended\n%param #{name}\ntoken A\n#{lexer}rule\ns: A A #{action}\nend\n"
    ast = Ibex::Frontend::Parser.new(source, file: "p.y", mode: :extended).parse
    Ibex::Normalizer.new(ast, mode: :extended).normalize
  end
end
