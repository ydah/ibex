# frozen_string_literal: true

require_relative "../test_helper"

# Lines of user code may be indented in the generated file, but never inside a literal or a block comment.
class MultilineUserCodeTest < Minitest::Test
  CODES = {
    "\"a  \n b\"" => "a  \n b",
    "'a\t\n\tb'" => "a\t\n\tb",
    "%q(a  \n b)" => "a  \n b",
    "/a  \n b/.source" => "a  \n b",
    "\"a \\\n  b\"" => "a   b",
    "\"\#{1}  \n b\"" => "1  \n b",
    "<<E\na  \n b\nE\n" => "a  \n b\n",
    "<<-E\na\n b\n  E\n" => "a\n b\n",
    "<<~E\n  a  \n   b\nE\n" => "a  \n b\n",
    "1\n=begin\n text\n=end\n'a'" => "a",
    "[1,  \n 2]" => [1, 2]
  }.freeze
  NEXT_TOKEN = "def next_token = (@tokens ||= [[:A, 1]]).shift\n"
  INNER = "---- inner\n#{NEXT_TOKEN}".freeze
  GRAMMARS = {
    action: ->(code) { "start: A {\n#{code}\n }\nend\n#{INNER}" },
    array_action: ->(code) { "start: A { val.dup;\n#{code}\n }\nend\n#{INNER}" },
    middle_action: ->(code) { "start: {\n#{code}\n } A { val[0] }\nend\n#{INNER}" },
    inline_action: ->(code) { "start: part { val[0] }\n%inline part: A {\n#{code}\n }\nend\n#{INNER}" },
    inner: ->(code) { "start: A { code }\nend\n#{INNER}def code\n#{code}\nend\n" },
    header: ->(code) { "start: A { CODE }\nend\n---- header\nCODE =\\\n#{code}\n#{INNER}" },
    footer: ->(code) { "start: A { CODE }\nend\n#{INNER}---- footer\nCODE =\\\n#{code}\n" }
  }.freeze

  def test_literals_keep_their_value_in_every_section
    CODES.each do |code, expected|
      GRAMMARS.each do |section, grammar|
        next if code.include?("=begin") && %i[header footer].include?(section)

        source = "class Code\noptions no_result_var\nrule\n#{grammar.call(code)}"
        assert_value(expected, source, "#{section}: #{code}", &:do_parse)
      end
    end
  end

  def test_literals_keep_their_value_in_lexer_actions_and_printers
    CODES.each do |code, expected|
      lexer = "class Code\ntoken A\nlexer\nA /a/ { |text|\n#{code}\n }\nend\nrule\nstart: A\nend\n"
      assert_value(expected, lexer, "lexer: #{code}") { |parser| parser.parse("a") }

      printer = "class Code\n%printer A {\n#{code}\n }\nrule\nstart: A\nend\n#{INNER}"
      assert_value(expected, printer, "printer: #{code}") do |parser|
        parser.send(parser.class.private_instance_methods(false).grep(/value_printer/).first, 1)
      end
    end
  end

  private

  def assert_value(expected, source, label)
    ast = Ibex::Frontend::Parser.new(source, file: "code.y", mode: :extended).parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast, mode: :extended).normalize).build
    [true, false].each do |line_convert|
      namespace = Module.new
      namespace.module_eval(Ibex::Codegen::Ruby.new(automaton, line_convert: line_convert).generate, "code.rb", 1)
      assert_equal expected, yield(namespace.const_get(:Code).new), "#{label} (line_convert: #{line_convert})"
    end
  end
end
