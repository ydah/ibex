# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/lalr/inadequacy_report"
require "ibex/verify/language_witness"

class ActionCorrespondenceTest < Minitest::Test
  MYSTERIOUS_CONFLICT = "s: A x D | B y D | A y E | B x E\nx: C\ny: C"

  def test_merged_states_that_change_an_action_are_reported
    grammar = grammar(MYSTERIOUS_CONFLICT)
    differences = report(grammar, :lalr).fetch(:differences)

    assert_equal([:action], differences.map { |difference| difference.fetch(:kind) }.uniq)
    names = differences.map { |difference| grammar.symbol_by_id(difference.fetch(:symbol)).name }
    assert_equal %w[D E], names.sort
    assert_empty report(grammar, :ielr).fetch(:differences)
  end

  def test_an_error_that_precedence_declares_is_still_compared
    canonical, target = %w[nonassoc left].map do |associativity|
      build(grammar("s: s A s | B", "prechigh\n#{associativity} A\npreclow\n"), :lr1)
    end
    differences = Ibex::Verify::ActionCorrespondence.new(canonical, target).verify.differences

    assert_equal([%i[error reduce]], differences.map { |entry| [entry.canonical[:type], entry.target[:type]] }.uniq)
  end

  def test_a_changed_language_is_always_reported
    random = Random.new(1)
    changed = Hash.new(0)
    200.times do
      grammar = grammar(rules(random))
      canonical = build(grammar, :lr1)
      %i[slr lalr ielr].each do |algorithm|
        automaton = build(grammar, algorithm)
        same = Ibex::Verify::ActionCorrespondence.new(canonical, automaton).verify.ok?
        next assert(same) if algorithm == :ielr
        next if Ibex::Verify::LanguageWitness.new(grammar, automaton, max_tokens: 5, max_cases: 300)
                                             .verify.differences.empty?

        refute same
        changed[algorithm] += 1
      end
    rescue Ibex::Error => e
      raise unless e.message.include?("productive")
    end
    assert_equal %i[lalr slr], changed.keys.sort
  end

  def test_the_number_of_compared_states_is_limited
    grammar = grammar(MYSTERIOUS_CONFLICT)
    canonical = build(grammar, :lr1)
    count = canonical.states.length
    results = [count, count - 1].map do |limit|
      Ibex::Verify::ActionCorrespondence.new(canonical, canonical, max_pairs: limit).verify
    end

    assert_equal([[true, count, false], [false, count - 1, true]],
                 results.map { |result| [result.ok?, result.explored, result.truncated] })
  end

  private

  def rules(random)
    %w[s x y z].map do |name|
      alternatives = Array.new(random.rand(1..3)) do
        Array.new(random.rand(0..3)) { (random.rand < 0.55 ? %w[A B C] : %w[s x y z]).sample(random: random) }.join(" ")
      end
      "#{name}: #{alternatives.uniq.join(' | ')}"
    end.join("\n")
  end

  def grammar(rules, precedence = "")
    source = "class Pairs\ntoken A B C D E\n#{precedence}rule\n#{rules}\nend\n"
    Ibex::Normalizer.new(Ibex::Frontend::Parser.new(source, file: "pairs.y").parse).normalize
  end

  def build(grammar, algorithm) = Ibex::LALR::Builder.new(grammar, algorithm: algorithm).build

  def report(grammar, algorithm)
    Ibex::LALR::InadequacyReport.new(build(grammar, :lr1), build(grammar, algorithm)).to_h
  end
end
