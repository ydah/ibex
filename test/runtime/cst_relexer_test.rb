# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/runtime/cst"

# An edit reuses the tokens before and after it only if the lexer gives the same tokens again.
class CSTRelexerTest < Minitest::Test
  CST = Ibex::Runtime::CST
  # `w` belongs to the state below Z, which the first letter chooses.
  NESTED = <<~GRAMMAR
    class NestedParser
    pragma extended
    pragma cst
    token A B C D WX WY
    lexer
      on 'a' { push_state :X; emit :A }
      on 'b' { push_state :Y; emit :B }
      state X do
        on 'c' { push_state :Z; emit :C }
        WX 'w'
      end
      state Y do
        on 'c' { push_state :Z; emit :C }
        WY 'w'
      end
      state Z do
        on 'd' { pop_state; emit :D }
      end
    end
    rule
    s: open C D tail
    open: A | B
    tail: WX | WY
    end
  GRAMMAR
  NUMBERS = "class NumbersParser\npragma cst\ntoken NUM\nlexer\nskip / /\nNUM /[0-9]+/\nend\nrule\ns: | s NUM\nend\n"

  def test_a_covered_lexer_state_can_change_a_later_token
    parser = generate(NESTED, :NestedParser)
    %w[acdw bcdw].permutation.each do |before, after|
      session = parser.incremental_session(CST::SourceText.new(before))
      session.edit([edit(0, 1, after[0])])

      fresh = parser.incremental_session(CST::SourceText.new(after))
      assert_equal fresh.result.syntax_root.green, session.result.syntax_root.green
      assert_equal fresh.token_memo.tokens, session.token_memo.tokens
      assert_equal 0, session.last_relex_result.reused_count
    end
  end

  def test_the_result_tells_which_tokens_an_edit_kept
    # The source has six tokens, because the end of the input counts. A token starts with the space before it.
    {
      [edit(2, 2, "9")] => [5, 2, 2], [edit(2, 2, "9 9")] => [5, 3, 3], [edit(2, 3, "")] => [4, 2, 2],
      [edit(0, 1, "7")] => [5, 1, 1], [edit(0, 0, "7 ")] => [5, 2, 2], [edit(11, 0, " 6")] => [6, 6, 6],
      [edit(10, 1, "6")] => [5, 5, 5], [edit(2, 2, "8"), edit(7, 2, "888")] => [3, 4, 4],
      [edit(2, 2, "888"), edit(5, 2, "")] => [3, 3, 3], [edit(0, 11, "")] => [1, 0, 0], [edit(5, 1, "3")] => [6, 3, 3]
    }.each do |edits, expected|
      session = generate(NUMBERS, :NumbersParser).incremental_session(CST::SourceText.new("1 22 3 44 5"))
      session.edit(edits)
      result = session.last_relex_result

      actual = [result.reused_count, result.scanned_count, result.resynchronized_at]
      assert_equal expected, actual, session.source_text.text
      assert_in_delta expected.first.fdiv(session.token_memo.tokens.length), result.reused_ratio
    end
  end

  private

  def edit(start, delete_length, insert_text)
    CST::TextEdit.new(start: start, delete_length: delete_length, insert_text: insert_text)
  end

  def generate(source, name)
    ast = Ibex::Frontend::Parser.new(source, file: "relexer.y").parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
    namespace = Module.new
    namespace.module_eval(Ibex::Codegen::Ruby.new(automaton).generate, "relexer.rb", 1)
    namespace.const_get(name)
  end
end
