# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/runtime/cst"

# Random edits with syntax errors, observers that fail, and small budgets give the same trees as new sessions.
class CSTSessionFaultsTest < Minitest::Test
  CST = Ibex::Runtime::CST
  STATE = %i[source_text result token_memo parse_memo last_relex_result last_blender last_full_fallback?].freeze
  PARTS = ["1", "22", "+", "(", ")", " ", "\n", "?", "1 + 2", "(3)", "+(4 5)"].freeze
  SOURCE = <<~GRAMMAR
    class SessionFaultsParser
    pragma cst
    token NUM PLUS LP RP
    lexer
      skip /[[:space:]]+/
      NUM /[0-9]+/
      PLUS '+'
      LP '('
      RP ')'
    end
    rule
    start: list
    list: | list item
    item: NUM opt | LP list RP | error
    opt: | PLUS NUM
    end
  GRAMMAR

  def test_an_edit_that_starts_recovery_keeps_the_order_of_the_source
    session = open_session("()11")
    session.edit([CST::TextEdit.new(start: 0, delete_length: 1, insert_text: "1")])

    assert_equal "1)11", session.result.syntax_root.to_source
    assert_like_a_new_session(session)
  end

  def test_a_failed_edit_changes_nothing
    random = Random.new(1)
    failed = 0
    25.times do
      failure = nil
      seen = 0
      session = open_session("1 (2) 3+4")
      session.observe do |event|
        seen += 1
        raise "observer: #{event.type}" if seen == failure
      end
      30.times do
        before = STATE.map { |name| session.public_send(name) }
        failure = seen + random.rand(1..60)
        edits = random_edits(session, random)
        begin
          session.edit(edits)
        rescue RuntimeError => e
          raise unless e.message.start_with?("observer: ")

          failed += 1
          STATE.zip(before) { |name, value| assert value.equal?(session.public_send(name)), name }
          failure = nil
          session.edit(edits)
        end
        assert_like_a_new_session(session)
      end
    end
    assert_operator failed, :>, 100
  end

  def test_small_budgets_do_not_change_the_trees
    random = Random.new(2)
    reasons = Array.new(40) do |index|
      limits = Ibex::Runtime::ResourceLimits.new(max_session_memo_bytes: [1, 2_000, 1_000_000][index % 3],
                                                 max_incremental_decomposed_nodes: [0, 3, 10_000][index / 3 % 3])
      found = []
      session = open_session("1 (2) 3+4", resource_limits: limits, blender: index < 36)
      session.observe { |event| found << event.data.fetch("reason") if event.type == :cst_fallback }
      20.times do
        session.edit(random_edits(session, random))
        assert_like_a_new_session(session)
      end
      found
    end

    assert_equal %w[decomposition_budget lexical_error memo_budget], reasons.flatten.uniq.sort
  end

  private

  def random_edits(session, random)
    size = session.source_text.text.bytesize
    places = Array.new(random.rand(1..2)) { [random.rand(0..size), random.rand(0..size)].sort }
    places = places.first(1) if places.length == 2 && !places.combination(2).all? { |a, b| a.last < b.first }
    places.map do |from, to|
      length = size > 40 ? to - from : [to - from, 3].min
      CST::TextEdit.new(start: from, delete_length: length, insert_text: PARTS.sample(random: random))
    end
  end

  def assert_like_a_new_session(session)
    source = session.source_text.text
    fresh = open_session(source).result

    assert_equal fresh.syntax_root.to_source, session.result.syntax_root.to_source
    assert_equal fresh.syntax_root.green, session.result.syntax_root.green, source
    assert_equal fresh.syntax_root.green.flags, session.result.syntax_root.green.flags, source
    assert_equal diagnostics(fresh), diagnostics(session.result), source
  end

  def diagnostics(result) = result.diagnostics.map { |entry| entry.is_a?(Hash) ? entry : entry.message }
  def open_session(text, **options) = parser_class.incremental_session(CST::SourceText.new(text), **options)

  def parser_class
    @parser_class ||= begin
      ast = Ibex::Frontend::Parser.new(SOURCE, file: "faults.y").parse
      automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
      namespace = Module.new
      namespace.module_eval(Ibex::Codegen::Ruby.new(automaton).generate, "faults_parser.rb")
      namespace.const_get(:SessionFaultsParser)
    end
  end
end
