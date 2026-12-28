# frozen_string_literal: true

require_relative "../test_helper"

# Compares the members of each generated signature with the members of the generated class.
class RBSMembersTest < Minitest::Test
  LEXER = "token NUM\nlexer\n  skip / +/\n  NUM /[0-9]+/ { |s| s.to_i }\n  on /[+;]/ { |s| emit s, s }\nend\n"
  NODES = "s: s '+' NUM @node Add(left, op, right) | NUM @node Num(value) | @node Empty()"
  GRAMMARS = {
    "a plain parser" => ["", "s: A { result = val[0] } | A A { result = [@1, val] } | A A A"],
    "an inline rule" => ["", "s: A x A { result = val }\n%inline x: A A { result = [val, @1] } | A { result = 1 } | "],
    "an action inside a rule" => ["", "s: A { result = 1 } A { result = val } | error { yyerrok }"],
    "a lexer" => [LEXER, "s: NUM ';'"], "a lexer and a syntax tree" => ["pragma cst\n#{LEXER}", "s: NUM ';'"],
    "several starts" => ["start s t\n", "s: A\nt: A A"],
    "several starts and a lexer" => ["start s t\n#{LEXER}", "s: NUM\nt: s"],
    "parameters" => ["%param ctx\n%param depth\n", "s: A { result = @ctx }"], "nodes" => ["", NODES],
    "nodes and a syntax tree" => ["pragma cst\n#{LEXER}", NODES],
    "lists and a syntax tree" => ["pragma cst\n#{LEXER}", "s: separated_list(NUM, ';') @node All(items)"],
    "a value printer" => ["%printer A { value.to_s }\n", "s: A"]
  }.freeze

  def test_the_signature_lists_exactly_the_members_of_the_class
    namespace_id = 0
    GRAMMARS.each do |name, (declarations, rules)|
      [false, true].each do |omit_action_call|
        automaton = automaton_for(declarations, rules)
        signature = Ibex::Codegen::RBS.new(automaton, omit_action_call: omit_action_call).generate
        source = Ibex::Codegen::Ruby.new(automaton, omit_action_call: omit_action_call).generate
        # TruffleRuby gives a class inside an unnamed module no name.
        namespace = self.class.const_set(:"Generated#{namespace_id += 1}", Module.new)
        namespace.module_eval(source, "members.rb", 1)

        assert_equal members(namespace.const_get(:A), "A"), declared(signature), name
      end
    end
  end

  private

  def automaton_for(declarations, rules)
    source = "class A::Members\npragma extended\n#{declarations}rule\n#{rules}\nend\n"
    Ibex::LALR::Builder.new(Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "m.y").parse).normalize).build
  end

  def members(type, path)
    nested, constants = type.constants(false).partition { |name| nested?(type, path, name) }
    # TruffleRuby gives node classes constants of its own.
    constants = [] if type.respond_to?(:members)
    nested.map { |name| members(type.const_get(name), "#{path}::#{name}") }
          .reduce({ path => [*constants.map(&:to_s), *methods_of(type)].sort }, :merge)
  end

  def nested?(type, path, name)
    value = type.const_get(name)
    value.is_a?(Module) && value.name.end_with?("#{path}::#{name}")
  end

  def methods_of(type)
    # Ruby defines the class methods of a node class, and the signature lists its fields as attributes.
    return [*type.members.map(&:to_s), "initialize", "self.new"] if type.respond_to?(:members)

    actions = type.private_instance_methods(false)
                  .map { |name| "private #{name}/#{type.instance_method(name).arity}" }
    methods = type.instance_methods(false).map(&:to_s) + type.singleton_methods(false).map { |name| "self.#{name}" }
    methods += actions
    methods += lexer_methods(type) if type.include?(Ibex::Runtime::GeneratedLexer)
    # A parser with parameters has a prepended module that stores them.
    type.ancestors.first == type ? methods : [*methods, "initialize"]
  end

  # The syntax tree methods of a lexer raise an error in a parser that builds no tree.
  def lexer_methods(type)
    names = Ibex::Runtime::GeneratedLexer.public_instance_methods.map(&:to_s)
    type.const_defined?(:CST_METADATA, false) ? names : names - %w[parse_syntax parse_with_syntax]
  end

  def declared(signature)
    path = []
    result = {}
    signature.each_line do |line|
      names = result[path.join("::")]
      case line
      when /\A *(?:module|class) ([\w:]+)/ then result[path.push(Regexp.last_match(1)).join("::")] = []
      when /\A *end$/ then path.pop
      when /\A *private def \w+: \((?<types>.*)\) ->/
        types = Regexp.last_match[:types].gsub(/\[.*?\]/, "tuple").split(", ")
        names << "private #{line[/\w+(?=:)/]}/#{types.size}"
      when /\A *(?:def |attr_reader )?((?:self\.)?[\w=?]+):/ then names << Regexp.last_match(1)
      end
    end
    assert_empty path
    result.transform_values(&:sort)
  end
end
