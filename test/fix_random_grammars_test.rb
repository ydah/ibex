# frozen_string_literal: true

require_relative "test_helper"

# Applies each proposal for small random grammars and compares the result with what the report says.
class FixRandomGrammarsTest < Minitest::Test
  TOKENS = %w[A B C].freeze
  NAMES = %w[s t u].freeze
  # The random grammars have no level that an override can use.
  OVERRIDE = "class P\nprechigh\n right B\npreclow\nrule\ns: A s | A s B s | C\nend\n"
  LIMITS = { equiv_samples: 10, equiv_max_configurations: 3000 }.freeze

  def test_the_reported_effects_of_each_proposal
    grammars = conflicting_grammars(120).to_a + [[OVERRIDE, build(OVERRIDE)]]
    categories = grammars.flat_map do |source, automaton|
      fixer, report = fix(source, automaton)
      report.fetch(:proposals).map do |proposal|
        changed = build(fixer.sources.fetch(proposal.fetch(:id), source), algorithm: proposal.fetch(:algorithm))
        assert_effects(proposal, automaton, changed, source)
        proposal.fetch(:category)
      end
    end
    assert_equal %w[precedence_declaration precedence_override], categories.uniq.sort
  end

  def test_a_racc_grammar_gets_no_extended_declarations
    conflicting_grammars(60, pragma: "").each do |source, automaton|
      _fixer, report = fix(source, automaton)
      refute_includes report.fetch(:rejections).map { |entry| entry.fetch(:reason) }, "candidate_build_failed", source
      texts = report.values_at(:proposals, :advice).flatten.map { |entry| entry.fetch(:unified_diff).to_s }
      texts.each { |diff| refute_match(/^\+\s*%/, diff) }
    end
  end

  private

  def assert_effects(proposal, before, after, source)
    summaries = [before, after].map(&:conflict_summary)
    counts = summaries.map { |summary| summary.values_at(:sr, :rr).sum }
    states = [before, after].map { |automaton| automaton.states.length }
    effects = proposal.fetch(:side_effects)
    assert_equal({ before: states[0], after: states[1], delta: states[1] - states[0] }, effects.fetch(:states), source)
    assert_equal counts[0] - counts[1], effects.fetch(:removed_conflicts), source
    assert_operator effects.fetch(:removed_conflicts), :>, 0
    assert summaries.last.fetch(:expectation_met), source
    assert summaries.last.fetch(:rr_expectation_met, true), source
  end

  def fix(source, automaton)
    fixer = Ibex::Fix.new(source, file: "g.y", grammar: automaton.grammar, automaton: automaton, algorithm: :lalr,
                                  mode: :default, **LIMITS)
    [fixer, fixer.run]
  end

  def conflicting_grammars(count, pragma: "pragma extended\n")
    random = Random.new(4)
    sources = Enumerator.produce do
      rules = NAMES.map { |name| "#{name}: #{alternatives(random).map { |items| items.join(' ') }.join(' | ')}\n" }
      "class P\n#{pragma}token #{TOKENS.join(' ')}\nrule\n#{rules.join}end\n"
    end
    conflicting = sources.lazy.filter_map do |source|
      automaton = build(source)
      [source, automaton] if automaton.conflict_summary.values_at(:sr, :rr).sum.between?(1, 6)
    end
    conflicting.first(count)
  end

  def alternatives(random)
    Array.new(random.rand(1..3)) { Array.new(random.rand(0..3)) { (TOKENS + NAMES).sample(random: random) } }.uniq
  end

  def build(source, algorithm: :lalr)
    ast = Ibex::Frontend::Parser.new(source, file: "g.y").parse
    Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize, algorithm: algorithm).build
  end
end
