# frozen_string_literal: true

require_relative "../test_helper"

class FrontendDSLEquivalenceTest < Minitest::Test
  TEXT = <<~GRAMMAR
    class Every < Base
    token NUM ID
    token ','
    options no_result_var
    error_on_expect_mismatch
    expect 3
    %expect-rr 1
    parser
      algorithm ielr
      entries shared
    end
    start list item
    %recover sync: ','
    %on_error_reduce item list
    %test accept "NUM"
    %test reject "ID ID"
    convert
    NUM ':number'
    end
    display NUM "a number"
    type NUM "Integer"
    %param ctx "Hash[Symbol, Integer]"
    %param depth
    %printer NUM {value.to_s}
    prechigh
    nonassoc UMINUS
    left ','
    right ID
    precedence LOW
    preclow
    rule
    list: item:first ',' (NUM | ID item):pair =UMINUS {first}
      |
    item: NUM? ID* item+ {nil} separated_list(NUM, ','):some separated_nonempty_list(ID, ','):more
    %inline pair(X, Y): X Y:last {val}
    twice: pair(NUM, ID?):both pair(ID, item)
    end
    ---- inner
    def a = 1
    ---- inner
    def b = 2
    ---- footer
    FOOTER = 1
  GRAMMAR

  def test_the_dsl_builds_the_tree_that_the_text_has
    text = Ibex::Frontend::Parser.new(TEXT, file: "every.y", mode: :extended).parse.to_h
    built = Ibex::Frontend::DSL.grammar(class_name: :Every, superclass: "Base") do |grammar|
      declare(grammar)
      define_rules(grammar)
      grammar.user_code(:inner, "def a = 1\n")
      grammar.user_code(:inner, "def b = 2\n")
      grammar.user_code(:footer, "FOOTER = 1\n")
    end.to_h
    assert_equal without_locations(text), without_locations(built)
  end

  def test_a_grammar_of_the_dsl_gives_a_parser
    ast = Ibex::Frontend::DSL.grammar(class_name: "Sums", file: "sums.rb") do |grammar|
      grammar.parser(algorithm: :ielr)
      grammar.rule(:add, parameters: %i[X], inline: true) do |rule|
        rule.alt(:X, "'+'", :X, action: "result = val[0] + val[2]")
      end
      grammar.rule(:sum) { |rule| rule.alt(grammar.call(:add, :N)) }
    end
    normalized = Ibex::Normalizer.new(ast, mode: :extended).normalize

    assert_equal :ielr, normalized.parser_contract.algorithm.value
    assert_equal ["sum -> N '+' N"], (normalized.productions.map do |production|
      names = [production.lhs, *production.rhs].map { |id| normalized.symbol_by_id(id).name }
      "#{names.first} -> #{names.drop(1).join(' ')}"
    end)
  end

  def test_a_wrong_setting_is_reported_at_its_place
    { { mode: :fast } => "dsl.rb:2:1: unknown parser setting mode",
      { algorithm: :ll } => "dsl.rb:2:1: parser.algorithm must be one of" }.each do |settings, message|
      ast = Ibex::Frontend::DSL.grammar(class_name: "P", file: "dsl.rb") do |grammar|
        grammar.parser(**settings)
        grammar.rule(:s) { |rule| rule.alt(:A) }
      end
      error = assert_raises(Ibex::Error) { Ibex::Normalizer.new(ast, mode: :extended).normalize }
      assert_includes error.message, message
    end
  end

  def test_metadata_must_be_one_line_of_text
    ["", " ", "a\nb", "a\rb", "a\tb"].each do |value|
      Ibex::Frontend::DSL.grammar(class_name: "P") do |grammar|
        assert_raises(ArgumentError, value.inspect) { grammar.display(:A, value) }
        assert_raises(ArgumentError, value.inspect) { grammar.type(:A, value) }
        assert_raises(ArgumentError, value.inspect) { grammar.param(:a, value) }
      end
    end
  end

  private

  def declare(grammar)
    grammar.token(:NUM, :ID)
    grammar.token("','")
    grammar.options(:no_result_var)
    grammar.error_on_expect_mismatch
    grammar.expect(3)
    grammar.expect_rr(1)
    grammar.parser(algorithm: :ielr, entries: :shared)
    grammar.start(:list, :item)
    grammar.recover_sync("','")
    grammar.on_error_reduce(:item, :list)
    grammar.test_accept("NUM")
    grammar.test_reject("ID ID")
    grammar.convert(:NUM, ":number")
    grammar.display(:NUM, "a number")
    grammar.type(:NUM, "Integer")
    grammar.param(:ctx, "Hash[Symbol, Integer]")
    grammar.param(:depth)
    grammar.printer(:NUM, "value.to_s")
    grammar.precedence(direction: :high_to_low) do |levels|
      levels.nonassoc(:UMINUS)
      levels.left("','")
      levels.right(:ID)
      levels.precedence(:LOW)
    end
  end

  def define_rules(grammar)
    grammar.rule(:list) do |rule|
      pair = grammar.group(:NUM, %i[ID item], as: :pair)
      rule.alt(grammar.ref(:item, as: :first), "','", pair, precedence: :UMINUS, action: "first")
      rule.alt
    end
    grammar.rule(:item) do |rule|
      rule.alt(grammar.optional(:NUM), grammar.star(:ID), grammar.plus(:item), grammar.inline("nil"),
               grammar.separated_list(:NUM, "','", as: :some),
               grammar.separated_list(:ID, "','", nonempty: true, as: :more))
    end
    grammar.rule(:pair, parameters: %i[X Y], inline: true) do |rule|
      rule.alt(:X, grammar.ref(:Y, as: :last), action: "val")
    end
    grammar.rule(:twice) do |rule|
      rule.alt(grammar.call(:pair, :NUM, grammar.optional(:ID), as: :both), grammar.call(:pair, :ID, :item))
    end
  end

  def without_locations(value)
    case value
    when Hash then value.except(:loc, :extended).transform_values { |entry| without_locations(entry) }
    when Array then value.map { |entry| without_locations(entry) }
    else value
    end
  end
end
