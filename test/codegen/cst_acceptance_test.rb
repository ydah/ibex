# frozen_string_literal: true

require_relative "../test_helper"

# A syntax tree has no diagnostics exactly when the same grammar without a syntax tree accepts the input.
class CSTAcceptanceTest < Minitest::Test
  RULES = {
    "a sequence" => "start: NUM ';' | '(' ')'", "a list" => "start: | start item\nitem: NUM ';' | '(' start ')'",
    "an operator" => "start: e\ne: NUM | e ';' NUM | '(' e ')'"
  }.freeze
  INPUTS = (0..4).flat_map { |length| ["1", ";", "(", ")"].repeated_permutation(length).map(&:join) }.freeze

  def test_diagnostics_are_empty_exactly_for_the_accepted_inputs
    RULES.each do |name, rules|
      plain, tree = ["", "pragma cst\n"].map { |pragma| build(pragma, rules) }
      accepted = INPUTS.select { |input| accepts?(plain, input) }

      refute_empty accepted, name
      assert_equal accepted, INPUTS.select { |input| tree.new.parse_syntax(input).diagnostics.empty? }, name
      assert_equal accepted, INPUTS.select { |input| tree.new.parse_with_syntax(input).diagnostics.empty? }, name
      assert_equal accepted, INPUTS.select { |input| session(tree, input).result.success? }, name
    end
  end

  def test_an_edit_that_cuts_the_input_short_reports_the_end_of_the_input
    session = session(build("pragma cst\n", RULES.fetch("a list")), "1;(1;)")
    assert_predicate session.result, :success?

    result = session.apply_edits([Ibex::Runtime::CST::TextEdit.new(start: 5, delete_length: 1, insert_text: "")])

    assert_equal :syntax_error, result.status
    assert_equal([[1, 6]], result.diagnostics.map do |diagnostic|
      diagnostic.data["location"].values_at("line", "column")
    end)
  end

  private

  def accepts?(parser_class, input)
    parser_class.new.parse(input)
    true
  rescue Ibex::Runtime::ParseError
    false
  end

  def session(parser_class, input)
    parser_class.syntax_session(input, execution_profile: :trusted_application_code)
  end

  def build(pragma, rules)
    source = "class Tree\npragma extended\n#{pragma}token NUM\nlexer\n  NUM /[0-9]+/\n  " \
             "on /[;()]/ { |text| emit text, text }\nend\nrule\n#{rules}\nend\n"
    grammar = Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "tree.y").parse).normalize
    namespace = Module.new
    namespace.module_eval(Ibex::Codegen::Ruby.new(Ibex::LALR::Builder.new(grammar).build).generate, "tree.rb", 1)
    namespace.const_get(:Tree)
  end
end
