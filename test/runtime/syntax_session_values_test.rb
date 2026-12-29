# frozen_string_literal: true

require_relative "../test_helper"

# Checks the values that a syntax session accepts and returns.
class SyntaxSessionValuesTest < Minitest::Test
  Runtime = Ibex::Runtime
  METRICS = { reused_ratio: 0.5, reused_tokens: 1, token_count: 2, fallback_reasons: [:budget] }.freeze
  DIAGNOSTIC = { kind: :syntax_error, data: { "state" => 1 } }.freeze
  RESULT = {
    revision: 0, syntax_root: nil, diagnostics: [], expected_tokens: ["NUM"],
    metrics: Runtime::SyntaxSessionMetrics.new(**METRICS), status: :ok
  }.freeze

  def test_metrics_accept_only_values_in_range
    assert_accepts Runtime::SyntaxSessionMetrics, METRICS,
                   reused_ratio: [0.0, 1.0], reused_tokens: [0], token_count: [0], fallback_reasons: [[]]
    assert_rejects Runtime::SyntaxSessionMetrics, METRICS,
                   reused_ratio: [1, nil, -0.1, 1.1, Float::NAN, Float::INFINITY], reused_tokens: [-1, 1.0, nil],
                   token_count: [-1, 1.0, nil], fallback_reasons: [nil, :budget, ["budget"], [:budget, nil]]
  end

  def test_diagnostics_accept_only_a_symbol_and_a_hash
    assert_equal({ "state" => 1 }, Runtime::SyntaxSessionDiagnostic.new(**DIAGNOSTIC).to_h)
    assert_rejects Runtime::SyntaxSessionDiagnostic, DIAGNOSTIC, kind: ["syntax_error", nil], data: [nil, [], "state"]
  end

  def test_results_accept_only_their_own_values
    diagnostic = Runtime::SyntaxSessionDiagnostic.new(**DIAGNOSTIC)
    assert_accepts Runtime::SyntaxSessionResult, RESULT,
                   revision: [0, 1], diagnostics: [[diagnostic]], expected_tokens: [[]], status: %i[ok syntax_error]
    assert_rejects Runtime::SyntaxSessionResult, RESULT,
                   revision: [-1, 1.0, nil], diagnostics: [nil, [DIAGNOSTIC], [diagnostic, nil]],
                   expected_tokens: [nil, "NUM", [:NUM]], metrics: [nil, METRICS], status: ["ok", :error, nil]
  end

  def test_a_session_needs_a_parser_class
    [nil, "Parser", String, Runtime::Parser.new].each do |parser_class|
      error = assert_raises(ArgumentError) do
        Runtime::SyntaxSession.new(parser_class, "", execution_profile: :trusted_application_code)
      end
      assert_equal "parser_class must inherit from Ibex::Runtime::Parser", error.message
    end
  end

  def test_cancelling_a_token_returns_true_each_time
    token = Runtime::CancellationToken.new

    refute_predicate token, :cancelled?
    2.times { assert_equal true, token.cancel! }
    assert_predicate token, :cancelled?
  end

  private

  def assert_accepts(type, valid, changes)
    each_change(changes) do |name, value|
      assert_equal value, type.new(**valid, name => value).public_send(name)
    end
  end

  # The message starts with the name of the wrong value.
  def assert_rejects(type, valid, changes)
    each_change(changes) do |name, value|
      error = assert_raises(ArgumentError, "#{name}: #{value.inspect}") { type.new(**valid, name => value) }
      assert_match(/\A(?:diagnostic )?#{name} must /, error.message)
    end
  end

  def each_change(changes)
    changes.each { |name, values| values.each { |value| yield name, value } }
  end
end
