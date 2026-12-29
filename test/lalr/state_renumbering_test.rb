# frozen_string_literal: true

require_relative "../test_helper"

# States get new numbers when unreachable ones are removed and when each start symbol has its own set.
class LALRStateRenumberingTest < Minitest::Test
  UNREACHABLE = <<~GRAMMAR
    class Unreachable
    token A B C D
    prechigh
      nonassoc HIGH
      nonassoc B
    preclow
    rule
    start: head | head B tail | C start | start D
    head: A =HIGH | A B C
    tail: C | C tail
    end
  GRAMMAR
  ENTRIES = <<~GRAMMAR
    class Entries
    pragma extended
    start sum list
    token NUM
    rule
    sum: sum '+' sum | NUM
    list: list list | item | other
    item: NUM
    other: NUM
    end
  GRAMMAR

  def test_unreachable_states_are_removed_without_a_change_of_the_language
    complete = build(UNREACHABLE)
    compact = build(UNREACHABLE, remove_unreachable: true)

    assert_equal 2, unreachable_count(complete)
    assert_equal 0, unreachable_count(compact)
    assert_equal complete.states.length - 2, compact.states.length
    assert_equal((0...compact.states.length).to_a, compact.states.map(&:id))
    assert_equal reachable_items(complete), reachable_items(compact)
    accepted = [%w[A], %w[A B C], %w[A B C C], %w[C A], %w[C C A B C], %w[A D], %w[C A B C D D]]
    rejected = [[], %w[B], %w[A B], %w[A C], %w[C], %w[A B C B C], %w[D A]]
    [complete, compact].each do |automaton|
      assert_equal(accepted, (accepted + rejected).select { |tokens| accepted?(automaton, tokens) })
    end
  end

  def test_conflicts_name_the_renumbered_states
    source = UNREACHABLE.sub("tail: C | C tail", "tail: C | C tail | tail C")
    complete, compact = [false, true].map { |remove| build(source, remove_unreachable: remove) }

    assert_operator compact.states.length, :<, complete.states.length
    assert_equal complete.conflict_summary, compact.conflict_summary
    [complete, compact].each do |automaton|
      automaton.states.each do |state|
        state.conflicts.each do |conflict|
          token = automaton.grammar.symbol(conflict.fetch(:symbol)).id
          assert_equal state.transitions.fetch(token, state.id), conflict.fetch(:shift_to), conflict.inspect
        end
      end
    end
  end

  def test_removal_keeps_an_automaton_that_has_no_unreachable_state
    complete, compact = [false, true].map { |remove| build(ENTRIES, remove_unreachable: remove) }

    assert_equal Ibex::IR::Serialize.dump(complete), Ibex::IR::Serialize.dump(compact)
  end

  def test_conflicts_of_separate_start_symbols_name_their_own_states
    automaton = build(ENTRIES, entry_isolation: true)
    conflicts = automaton.states.flat_map { |state| state.conflicts.map { |conflict| [state, conflict] } }
    entries = conflicts.map { |_state, conflict| conflict.fetch(:entries) }.uniq

    assert_equal [["sum"], ["list"]], entries
    assert_equal(%i[shift_reduce reduce_reduce], conflicts.map { |_state, conflict| conflict.fetch(:type) }.uniq)
    conflicts.each do |state, conflict|
      assert_includes state.transitions.values, conflict.fetch(:shift_to) if conflict.key?(:shift_to)
      assert_operator state.id, :>=, automaton.entry_states.fetch(conflict.fetch(:entries).first)
    end
    assert_equal build(ENTRIES, starts: ["sum"]).states.length, automaton.entry_states.fetch("list")
  end

  private

  def build(source, **options)
    ast = Ibex::Frontend::Parser.new(source, file: "states.y").parse
    Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize, algorithm: :ielr, **options).build
  end

  def unreachable_count(automaton) = automaton.states.length - reachable(automaton).length

  def reachable(automaton)
    found = automaton.entry_states.values
    found.each do |id|
      state = automaton.states.fetch(id)
      shifts = state.actions.values.filter_map { |action| action[:state] }
      found.concat((shifts + state.gotos.values).uniq - found)
    end
  end

  def reachable_items(automaton)
    reachable(automaton).map { |id| automaton.states.fetch(id).items.map { |item| [item.production, item.dot] } }
  end

  def accepted?(automaton, tokens)
    namespace = Module.new
    namespace.module_eval(Ibex::Codegen::Ruby.new(automaton).generate, "states.rb", 1)
    parser = namespace.const_get(automaton.grammar.class_name).new
    remaining = tokens.map { |token| [token.to_sym, token] }
    parser.define_singleton_method(:next_token) { remaining.shift }
    parser.do_parse
    true
  rescue Ibex::Runtime::ParseError
    false
  end
end
