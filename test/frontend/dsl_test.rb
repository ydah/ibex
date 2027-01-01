# frozen_string_literal: true

require_relative "../test_helper"
require "ripper"

class FrontendDSLTest < Minitest::Test
  def test_text_and_dsl_frontends_produce_semantically_equal_ir
    text = <<~GRAMMAR
      class DSLCalc
      token NUM
      preclow
      left '+'
      prechigh
      start expr
      rule
      expr: expr '+' expr { result = val[0] + val[2] }
          | NUM { result = val[0] }
      end
      ---- inner
      def marker = :text
    GRAMMAR
    text_ast = Ibex::Frontend::Parser.new(text, file: "text.y").parse
    dsl_ast = Ibex::Frontend::DSL.grammar(class_name: "DSLCalc") do |grammar|
      grammar.token(:NUM)
      grammar.precedence { |levels| levels.left("'+'") }
      grammar.start(:expr)
      grammar.rule(:expr) do |rule|
        rule.alt(:expr, "'+'", :expr, action: " result = val[0] + val[2] ")
        rule.alt(:NUM, action: " result = val[0] ")
      end
      grammar.user_code(:inner, "def marker = :text\n")
    end
    text_ir = Ibex::Normalizer.new(text_ast).normalize.to_h
    dsl_ir = Ibex::Normalizer.new(dsl_ast).normalize.to_h
    assert_equal without_locations(text_ir), without_locations(dsl_ir)
  end

  def test_dsl_supports_extended_items_and_named_references
    ast = Ibex::Frontend::DSL.grammar(class_name: "DSLList") do |grammar|
      grammar.rule(:start) do |rule|
        items = grammar.star(grammar.ref(:ITEM, as: :items))
        rule.alt(items, grammar.group(%i[A B], as: :pair), grammar.separated_list(:C, :D, as: :list),
                 action: " result = items ")
      end
    end
    grammar = Ibex::Normalizer.new(ast, mode: :extended).normalize
    user = grammar.productions.last
    assert_equal [{ name: "items", index: 0 }, { name: "pair", index: 1 }, { name: "list", index: 2 }],
                 user.action.named_refs
    assert(grammar.productions.any? { |production| production.origin[:kind] == :star_expansion })
  end

  def test_dsl_supports_constructor_parameters
    ast = Ibex::Frontend::DSL.grammar(class_name: "Configured") do |grammar|
      grammar.param(:context, "Hash[Symbol, Integer]")
      grammar.param(:lexer)
      grammar.rule(:start) { |rule| rule.alt(:TOKEN) }
    end

    ir = Ibex::Normalizer.new(ast, mode: :extended).normalize
    assert_equal(
      [{ name: "context", semantic_type: "Hash[Symbol, Integer]" }, { name: "lexer", semantic_type: nil }],
      ir.parser_parameters
    )
  end

  def test_dsl_supports_multiple_start_symbols
    ast = Ibex::Frontend::DSL.grammar(class_name: "Entries") do |grammar|
      grammar.start(:program, :expression)
      grammar.rule(:program) { |rule| rule.alt(:PROGRAM) }
      grammar.rule(:expression) { |rule| rule.alt(:EXPRESSION) }
    end

    ir = Ibex::Normalizer.new(ast, mode: :extended).normalize
    assert_equal %w[program expression], ir.starts
  end

  def test_dsl_supports_recovery_policies
    ast = Ibex::Frontend::DSL.grammar(class_name: "Recovering") do |grammar|
      grammar.token("';'", "'}'")
      grammar.recover_sync("';'", "'}'")
      grammar.on_error_reduce(:expression, :statement)
      grammar.rule(:statement) { |rule| rule.alt(:expression, "';'") }
      grammar.rule(:expression) { |rule| rule.alt(:TOKEN) }
    end

    ir = Ibex::Normalizer.new(ast, mode: :extended).normalize

    assert_equal(
      { sync_tokens: ["';'", "'}'"], on_error_reduce: [%w[expression statement]] },
      ir.recovery
    )
  end

  def test_dsl_supports_value_printers
    ast = Ibex::Frontend::DSL.grammar(class_name: "Printed") do |grammar|
      grammar.printer(:TOKEN, "\"token=\#{value}\"")
      grammar.rule(:start) { |rule| rule.alt(:TOKEN) }
    end

    ir = Ibex::Normalizer.new(ast, mode: :extended).normalize
    assert_equal "TOKEN", ir.value_printers.fetch(0).fetch(:symbol)
    assert_equal "\"token=\#{value}\"", ir.value_printers.fetch(0).fetch(:code)
  end

  def test_dsl_supports_nested_groups
    ast = Ibex::Frontend::DSL.grammar(class_name: "DSLGroup") do |grammar|
      grammar.rule(:start) do |rule|
        pair = grammar.group(%i[A B])
        rule.alt(grammar.plus(grammar.group([pair], [:C])))
      end
    end
    grammar = Ibex::Normalizer.new(ast, mode: :extended).normalize
    origins = grammar.productions.map { |production| production.origin[:kind] }
    assert_operator origins.count(:group_expansion), :>=, 3
    assert_includes origins, :plus_expansion
  end

  def test_dsl_supports_convert_options_and_user_code
    ast = Ibex::Frontend::DSL.grammar(class_name: "Configured") do |grammar|
      grammar.token(:NUM)
      grammar.options(:no_result_var)
      grammar.expect(2)
      grammar.convert(:NUM, ":number")
      grammar.rule(:start) { |rule| rule.alt(:NUM, action: " val[0] ") }
      grammar.user_code(:header, "HEADER\n")
    end
    ir = Ibex::Normalizer.new(ast).normalize
    refute ir.options[:result_var]
    assert_equal 2, ir.expect
    assert_equal ":number", ir.conversions["NUM"]
    assert_equal "HEADER\n", ir.user_code["header"]
  end

  def test_dsl_supports_symbol_display_names_and_semantic_types
    ast = Ibex::Frontend::DSL.grammar(class_name: "Typed") do |grammar|
      grammar.token(:NUM)
      grammar.display(:NUM, "number")
      grammar.type(:NUM, "Integer")
      grammar.type(:start, "AST::Node")
      grammar.rule(:start) { |rule| rule.alt(:NUM) }
    end
    ir = Ibex::Normalizer.new(ast, mode: :extended).normalize

    assert_equal "number", ir.symbol("NUM").display_name
    assert_equal "Integer", ir.symbol("NUM").semantic_type
    assert_equal "AST::Node", ir.symbol("start").semantic_type
  end

  def test_rule_action_accepts_any_object_with_a_string_representation
    action = Object.new
    action.define_singleton_method(:to_s) { " result = :converted " }
    ast = Ibex::Frontend::DSL.grammar(class_name: "ConvertedAction") do |grammar|
      grammar.rule(:start) { |rule| rule.alt(:TOKEN, action: action) }
    end

    assert_equal " result = :converted ", ast.rules.first.alternatives.first.action.code
  end

  def test_names_that_ruby_cannot_read_are_rejected
    [nil, "", "'+", "''", "1", "a b"].each do |name|
      error = assert_raises(ArgumentError, name.inspect) { grammar_of(name) }
      assert_includes error.message, %(symbol name #{name.to_s.inspect} must be an identifier or a quoted literal)
      assert_raises(ArgumentError, name.inspect) { Ibex::Frontend::DSL.grammar(class_name: "P") { |g| g.token(name) } }
    end
    ["calc", "My Parser", "A::b", "::A", nil].each do |name|
      error = assert_raises(ArgumentError, name.inspect) { grammar_of(:A, class_name: name) }
      assert_equal "class name #{name.to_s.inspect} must be a Ruby constant", error.message
    end
  end

  def test_names_that_ruby_can_read_generate_a_valid_parser
    [:NUM, "'+'", '"a b"', :+, "É", :A1].each do |name|
      grammar = Ibex::Normalizer.new(grammar_of(name, class_name: "My::Parser")).normalize
      source = Ibex::Codegen::Ruby.new(Ibex::LALR::Builder.new(grammar).build).generate
      assert valid_ruby?(source), name.inspect
    end
  end

  private

  def grammar_of(name, class_name: "P")
    Ibex::Frontend::DSL.grammar(class_name: class_name) { |grammar| grammar.rule(:start) { |rule| rule.alt(name) } }
  end

  def valid_ruby?(source)
    !Ripper.sexp(source).nil?
  end

  def without_locations(value)
    case value
    when Array then value.map { |item| without_locations(item) }
    when Hash
      value.each_with_object({}) do |(key, item), result|
        result[key] = without_locations(item) unless %i[loc source_provenance].include?(key.to_sym)
      end
    else value
    end
  end
end
