# frozen_string_literal: true

require_relative "../test_helper"

# Random grammars with several start symbols, compared with one parser for each start symbol.
class EntryConflictsTest < Minitest::Test
  SETTINGS = [{ algorithm: :slr }, { algorithm: :lalr }, { algorithm: :ielr }, { algorithm: :lr1 },
              { algorithm: :lalr, lalr_strategy: :canonical_merge },
              { algorithm: :ielr, ielr_strategy: :direct }].freeze

  def test_each_conflict_names_the_entries_that_reach_it
    composite = each_grammar(6, 300) do |grammar, settings, source|
      automaton = Ibex::LALR::Builder.new(grammar, **settings).build
      alone = grammar.starts.flat_map { |name| conflicts(single(grammar, settings, name).build) }.uniq
      automaton.states.flat_map do |state|
        state.conflicts.map do |conflict|
          assert_equal entries_that_reach(automaton, state.id), conflict[:entries], source
          assert_equal !alone.include?(key(conflict)), conflict.fetch(:composite, false), source
          conflict.key?(:composite)
        end
      end
    end

    assert_operator composite.flatten.count(true), :>, 10
    assert_operator composite.flatten.count(false), :>, 100
  end

  def test_isolated_entries_are_the_separate_parsers_one_after_another
    each_grammar(7, 120) do |grammar, settings, source|
      builder = Ibex::LALR::Builder.new(grammar, entry_isolation: true, profile: true, **settings)
      automaton = builder.build
      offset = 0
      metrics = grammar.starts.map do |name|
        alone = single(grammar, settings, name, profile: true)
        offset += assert_part(automaton, alone.build, name, offset, source)
        alone.metrics
      end

      assert_equal automaton.states.length, offset
      assert_metrics builder.metrics, metrics, source
    end
  end

  # A level without associativity removes shifts, so some states cannot be reached.
  def test_the_metrics_count_the_states_and_the_items_of_the_table
    removed = each_grammar(8, 90, "prechigh\n  nonassoc A\n  left B\npreclow\n") do |grammar, settings, source|
      complete, compact, plain = [{ profile: true }, { profile: true, remove_unreachable: true }, {}].map do |options|
        builder = Ibex::LALR::Builder.new(grammar, **options, **settings)
        [builder.build.states, builder.metrics]
      end
      [complete, compact].each { |states, metrics| assert_equal counts(states), final_counts(metrics), source }
      assert_equal [plain.first.length, nil, nil], final_counts(plain.last)
      assert_equal complete.first.length - compact.first.length, compact.last.ielr_unreachable_removed, source
      compact.last.ielr_unreachable_removed
    end

    assert_operator removed.count(&:positive?), :>, 5
  end

  def test_one_entry_is_not_named_in_its_conflicts
    each_grammar(9, 60) do |grammar, settings, source|
      automaton = single(grammar, settings, "s").build
      assert(automaton.states.flat_map(&:conflicts).none? { |conflict| conflict.key?(:entries) }, source)
    end
  end

  private

  def counts(states)
    items = states.flat_map(&:items)
    [states.length, items.length, items.sum { |item| item.lookaheads.length }]
  end

  def final_counts(metrics) = [metrics.final_states, metrics.final_items, metrics.final_lookahead_items]

  def assert_part(automaton, part, name, offset, source)
    assert_equal offset + part.entry_states.fetch(name), automaton.entry_states.fetch(name), source
    states = automaton.states[offset, part.states.length]
    assert_equal conflicts(part), states.flat_map(&:conflicts).map { |conflict| key(conflict) }, source
    assert(states.flat_map(&:conflicts).all? { |conflict| conflict.fetch(:entries) == [name] })
    part.states.length
  end

  def assert_metrics(metrics, parts, source)
    (metrics.members - [:strategy]).each do |name|
      values = parts.map { |part| part.public_send(name) }
      expected = values.all? ? [values.sum] : [nil]
      assert_equal expected, [metrics.public_send(name)], "#{name}\n#{source}"
    end
  end

  def each_grammar(seed, count, levels = "")
    random = Random.new(seed)
    Array.new(count) do |index|
      rules = [any_rules(random), rules_with_a_shared_end(random)].fetch(index % 2)
      rules += "u: B B u | u u | B\n" unless levels.empty?
      source = "class P\npragma extended\ntoken A B C\n#{levels}start s t\nrule\n#{rules}end\n"
      ast = Ibex::Frontend::Parser.new(source, file: "entry.y", mode: :extended).parse
      yield Ibex::Normalizer.new(ast, mode: :extended).normalize, SETTINGS[index / 2 % SETTINGS.length], source
    end
  end

  def any_rules(random)
    %w[s t u].map do |name|
      bodies = Array.new(random.rand(1..3)) do
        Array.new(random.rand(0..3)) { %w[s t u A B C].sample(random: random) }.join(" ")
      end
      "#{name}: #{bodies.uniq.join(' | ')}\n"
    end.join
  end

  def rules_with_a_shared_end(random)
    last = -> { %w[A B C].sample(random: random) }
    alone = ["", " | C w", " | C x A | C y A | C x B | C y B"].sample(random: random)
    "s: A u #{last.call} | A v #{last.call}#{alone}\nt: B u #{last.call} | B v #{last.call}\nu: C\nv: C\n" \
      "w: w A w | w B w | C\nx: A\ny: A\n"
  end

  def single(grammar, settings, name, **options)
    Ibex::LALR::Builder.new(grammar, starts: [name], **options, **settings)
  end

  def conflicts(automaton) = automaton.states.flat_map(&:conflicts).map { |conflict| key(conflict) }
  def key(conflict) = [conflict[:type], conflict[:symbol], conflict[:reduce] || conflict[:reductions]]

  def entries_that_reach(automaton, state)
    automaton.entry_states.select do |_name, first|
      seen = [first]
      seen.each { |id| seen.concat(automaton.states.fetch(id).transitions.values - seen) }
      seen.include?(state)
    end.keys
  end
end
