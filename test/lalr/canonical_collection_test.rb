# frozen_string_literal: true

require_relative "../test_helper"

class CanonicalCollectionTest < Minitest::Test
  # Builds canonical LR(1) one item at a time and merges states by definition.
  class ItemwiseBuilder < Ibex::LALR::Builder
    private

    def automaton_collection
      states, transitions = itemwise_collection
      groups = state_groups(states, transitions)
      items = groups.map do |members|
        lookaheads = members.flat_map { |id| states[id].to_a }.group_by { |item| item.take(2) }
        lookaheads.transform_values { |all| Set.new(all.map(&:last)) }
      end
      apply_slr_lookaheads(items) if @algorithm == :slr
      edges = groups.map { |members| target_groups(groups, transitions[members.first]) }
      [items, edges, canonical_profile(canonical_collection, strategy: :itemwise)]
    end

    def state_groups(states, transitions)
      case @algorithm
      when :lr1 then states.each_index.map { |id| [id] }
      when :ielr then partitions(states, transitions)
      else states.each_index.group_by { |id| core(states[id]) }.values
      end
    end

    def target_groups(groups, edges)
      edges.transform_values { |target| groups.index { |group| group.include?(target) } }
    end

    def itemwise_collection
      states = @start_names.map { |name| itemwise_closure([[augmented_production(name), 0, 0]]) }
      transitions = []
      states.each do |items|
        moves = items.group_by { |production, dot, _token| rhs_for(production)[dot] }
        moves.delete(nil)
        transitions << moves.keys.sort.to_h do |symbol|
          target = itemwise_closure(moves[symbol].map { |production, dot, token| [production, dot + 1, token] })
          states << target unless states.include?(target)
          [symbol, states.index(target)]
        end
      end
      [states, transitions]
    end

    def itemwise_closure(seed)
      queue = seed.dup
      items = Set.new(seed)
      while (production, dot, token = queue.shift)
        symbol, *rest = rhs_for(production).drop(dot)
        tokens = terminal_ids(@sets.first_of_sequence(rest))
        tokens |= [token] if @sets.sequence_nullable?(rest)
        @grammar.productions.each do |candidate|
          next unless candidate.lhs == symbol

          tokens.each { |id| queue << [candidate.id, 0, id] if items.add?([candidate.id, 0, id]) }
        end
      end
      items
    end

    def core(items) = items.map { |item| item.take(2) }.uniq.sort

    def partitions(states, transitions)
      actions = states.each_index.map { |id| actions_of(states[id], transitions[id]) }
      groups = states.each_index.group_by { |id| core(states[id]) }.values.flat_map do |members|
        members.each_with_object([]) do |id, parts|
          part = parts.find { |candidate| compatible?(actions.values_at(*candidate, id)) }
          part ? part << id : parts << [id]
        end
      end
      refined = refine(groups, transitions)
      until refined == groups
        groups = refined
        refined = refine(groups, transitions)
      end
      groups
    end

    def refine(groups, transitions)
      groups.flat_map do |members|
        members.group_by { |id| target_groups(groups, transitions[id]) }.values
      end
    end

    def actions_of(items, edges)
      actions = Hash.new { |hash, key| hash[key] = Set.new }
      edges.each_key { |symbol| actions[symbol] << :shift if @grammar.symbol_by_id(symbol).terminal? }
      items.each do |production, dot, token|
        actions[token] << [production, -1].max if dot == rhs_for(production).length
      end
      actions
    end

    def compatible?(members)
      members.flat_map(&:keys).uniq.all? do |token|
        members.filter_map { |actions| actions[token] if actions.key?(token) }.uniq.one?
      end
    end
  end

  CONFIGURATIONS = [
    { algorithm: :lr1 },
    { algorithm: :ielr },
    { algorithm: :lalr, lalr_strategy: :canonical_merge },
    { algorithm: :slr, lalr_strategy: :canonical_merge }
  ].freeze

  def test_canonical_strategies_match_itemwise_construction
    [nullable_recursive_grammar, sparse_symbol_grammar, split_grammar].each do |source|
      assert_itemwise_equivalence(normalize(source))
    end
  end

  def test_multiple_and_isolated_entries_match_itemwise_construction
    grammar = normalize(multiple_entry_grammar, mode: :extended)

    assert_itemwise_equivalence(grammar)
    assert_itemwise_equivalence(grammar, entry_isolation: true)
  end

  def test_random_grammars_match_itemwise_construction
    40.times { |seed| assert_itemwise_equivalence(normalize(random_grammar(seed))) }
  end

  def test_direct_and_merged_lalr_agree_when_items_have_no_lookahead
    grammar = normalize(<<~GRAMMAR)
      class NoLookahead
      rule
      start: a a '+'
      a: start Z '+'
      end
    GRAMMAR
    direct = Ibex::LALR::Builder.new(grammar).build
    merged = Ibex::LALR::Builder.new(grammar, lalr_strategy: :canonical_merge).build

    assert_equal merged.to_h, direct.to_h
    assert(direct.states.flat_map(&:items).none? { |item| item.lookaheads.empty? })
    assert Ibex::LALR::Builder.new(grammar, algorithm: :ielr, ielr_strategy: :direct).build
  end

  private

  def assert_itemwise_equivalence(grammar, **options)
    CONFIGURATIONS.each do |configuration|
      expected = ItemwiseBuilder.new(grammar, **configuration, **options).build
      builder = Ibex::LALR::Builder.new(grammar, **configuration, **options)

      assert_equal expected.to_h, builder.build.to_h, configuration.inspect
      assert_equal expected.to_h, builder.build.to_h, "repeated #{configuration.inspect}"
    end
  end

  def normalize(source, mode: :default)
    ast = Ibex::Frontend::Parser.new(source, file: "canonical.y", mode: mode).parse
    Ibex::Normalizer.new(ast, mode: mode).normalize
  end

  def nullable_recursive_grammar
    <<~GRAMMAR
      class NullableRecursive
      token OPEN CLOSE ITEM COMMA
      rule
      start: OPEN values CLOSE
      values: values COMMA value | value |
      value: ITEM | OPEN values CLOSE
      end
    GRAMMAR
  end

  # LALR(1) merges the two states after C and gets a conflict that LR(1) does not have.
  def split_grammar
    <<~GRAMMAR
      class Split
      rule
      start: A e X | B e Y | A f Y | B f X
      e: C
      f: C
      end
    GRAMMAR
  end

  def multiple_entry_grammar
    <<~GRAMMAR
      class MultipleEntries
      pragma extended
      start program expression
      token A B C
      rule
      program: sequence B
      expression: sequence C
      sequence: sequence A |
      end
    GRAMMAR
  end

  def sparse_symbol_grammar
    tokens = Array.new(130) { |index| "TOKEN_#{index}" }
    rhs = Array.new(24) { |index| "TOKEN_#{(index * 29) % tokens.length}" }
    <<~GRAMMAR
      class SparseSymbols
      token #{tokens.join(' ')}
      rule
      start: sequence TOKEN_129 | TOKEN_91 sequence
      sequence: #{rhs.join(' ')} | sequence TOKEN_89 |
      end
    GRAMMAR
  end

  def random_grammar(seed)
    random = Random.new(seed)
    rules = %w[start a b].to_h do |name|
      [name, Array.new(1 + random.rand(3)) do
        Array.new(random.rand(4)) { %w[start a b X Y Z].sample(random: random) }.join(" ")
      end.uniq]
    end
    "class Random#{seed}\nrule\n#{rules.map { |name, bodies| "#{name}: #{bodies.join(' | ')}" }.join("\n")}\nend\n"
  end
end
