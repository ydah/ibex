# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/frontend/regenerator"

class FrontendRaccSyntaxTest < Minitest::Test
  def test_a_misaligned_definition_starts_a_rule_only_in_compatible_mode
    source = "class P\nrule\n  first: second\n    second: TOKEN\nend\n"

    assert_equal %w[first second], parse(source).rules.map(&:lhs)
    extended = parse(source, mode: :extended).rules
    assert_equal(["first"], extended.map(&:lhs))
    assert_equal "TOKEN", extended.first.alternatives.first.items.last.named_reference
  end

  def test_a_tightly_written_named_reference_keeps_its_diagnostic
    error = assert_raises(Ibex::Error) { parse("class P\nrule\nexpr: expr:left '+'\nend\n") }

    assert_equal "racc.y:3:11: named references require extended mode", error.message
  end

  def test_diagnostics_recover_at_misaligned_rules
    source = "class P\nrule\n  a: X? b\n     b: Y? c\n   c: Z\nend\n"
    result = Ibex::Frontend::Parser.new(source, file: "racc.y").parse_with_diagnostics

    assert_equal([3, 4], result.diagnostics.map { |diagnostic| diagnostic.location.line })
  end

  def test_repeated_precedence_overrides_are_rejected
    error = assert_raises(Ibex::Error) { parse("class P\nrule\ns: A =LOW B =HIGH\nend\n") }

    assert_match(/\Aracc\.y:3:/, error.message)
  end

  def test_error_on_expect_mismatch_is_a_standalone_declaration
    source = "class P\ntoken A\nerror_on_expect_mismatch\nexpect 1\nrule\ns: A\nend\n"
    ast = parse(source)

    assert_equal ["error_on_expect_mismatch"], ast.declarations[1].names
    grammar = Ibex::Normalizer.new(ast).normalize
    assert grammar.options.fetch(:error_on_expect_mismatch)
    dumped = Ibex::IR::Serialize.dump(grammar)
    assert_equal dumped, Ibex::IR::Serialize.dump(Ibex::IR::Serialize.load(dumped))
    assert_includes Ibex::Frontend::Formatter.format(source), "\nerror_on_expect_mismatch\n"
  end

  def test_external_user_code_files_are_reported_explicitly
    error = assert_raises(Ibex::Error) { parse("class P\nrule\ns: A\nend\n---- header = lib.rb\n") }

    assert_equal "racc.y:5:1: external user-code files are not supported; move the code into this section",
                 error.message
  end

  def test_unknown_user_code_sections_are_rejected
    error = assert_raises(Ibex::Error) { parse("class P\nrule\ns: A\nend\n---- headers\n") }

    assert_equal "racc.y:5:1: expected ---- header, inner, or footer", error.message
  end

  private

  def parse(source, mode: :default)
    generated = Ibex::Frontend::Parser.new(source, file: "racc.y", mode: mode).parse
    bootstrap = Ibex::Frontend::BootstrapParser.new(source, file: "racc.y", mode: mode).parse
    assert_equal bootstrap.to_h, generated.to_h
    generated
  end
end
