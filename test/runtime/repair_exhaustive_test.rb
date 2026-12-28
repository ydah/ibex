# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/runtime"

# Tries every edit of short inputs on another LR machine and checks that the search selects the best one.
class RepairExhaustiveTest < Minitest::Test
  Input = Ibex::Runtime::RepairInput
  RANKS = { delete: 0, insert: 1, replace: 2 }.freeze
  GRAMMARS = [
    "s: s '+' t | t\nt: t '*' f | f\nf: '(' s ')' | N",
    "s: l\nl: | l i\ni: N '=' e ';' | '{' l '}'\ne: N | e '+' N",
    "s: '[' o ']'\no: | m\nm: v | m ',' v\nv: N | s",
    "s: N s N | '+' | '(' s ')'"
  ].freeze
  POLICIES = [
    {}, { max_cost: 2, success_shifts: 2 }, { insert_cost: 2, delete_cost: 1, replace_cost: 1, max_cost: 2 },
    { insert_cost: 1, delete_cost: 2, replace_cost: 3, success_shifts: 1 }, { max_cost: 1 }
  ].map { |values| Ibex::Runtime::RepairPolicy.new(max_configurations: 1_000_000, **values) }.freeze

  # Finds every repair without any order or memory.
  class Exhaustive
    attr_reader :missing

    def initialize(automaton, tokens, policy, complete)
      @machine = Ibex::Equiv::Machine.new(automaton, entry: "s", max_actions: 10_000, max_stack: 256)
      @names = automaton.grammar.terminals.reject(&:reserved).map(&:name)
      @tokens = tokens
      @policy = policy
      @complete = complete
      @missing = false
      @found = []
    end

    def run
      visit(@machine.start, 0, 0, 0, [])
      @found
    end

    private

    def visit(state, position, shifts, cost, edits)
      return @found << edits if edits.any? && shifts >= @policy.success_shifts
      return read(state, position, shifts, cost, edits) if position < @tokens.length
      return @missing = true unless @complete
      return @found << edits if edits.any? && @machine.finish(state).status == :accepted

      try(:insert, [state, position, shifts, cost + @policy.insert_cost, edits])
    end

    def read(state, position, shifts, cost, edits)
      kept = @machine.push(state, @tokens[position])
      visit(kept, position + 1, shifts + 1, cost, edits) unless kept.status
      deleted = cost + @policy.delete_cost
      visit(state, position + 1, shifts, deleted, edits + [[:delete, position, @tokens[position]]]) if
        deleted <= @policy.max_cost
      try(:insert, [state, position, shifts, cost + @policy.insert_cost, edits])
      try(:replace, [state, position + 1, shifts + 1, cost + @policy.replace_cost, edits])
    end

    def try(kind, following)
      state, position, shifts, cost, edits = following
      return if cost > @policy.max_cost

      place = kind == :replace ? position - 1 : position
      @names.each do |name|
        changed = @machine.push(state, name)
        visit(changed, position, shifts, cost, edits + [[kind, place, name]]) unless changed.status
      end
    end
  end

  def test_the_best_repair_is_selected
    random = Random.new(2)
    statuses = Hash.new(0)
    GRAMMARS.product(%i[compact plain]).each do |rules, table|
      automaton, tables = build(rules, table)
      POLICIES.each do |policy|
        20.times do
          tokens = Array.new(random.rand(0..5)) { names(automaton).sample(random: random) }
          complete = random.rand < 0.7
          next unless wrong_start?(automaton, tokens, complete)

          result = search(tables, automaton, tokens, policy, complete)
          expected = best(automaton, tokens, policy, complete)

          assert_equal expected, [result.status, result.plan && edits(result.plan)], [rules, tokens, policy].inspect
          statuses[result.status] += 1
        end
      end
    end
    assert_equal %i[need_input not_found selected], statuses.keys.sort
  end

  def test_the_search_stops_after_its_configurations
    automaton, tables = build(GRAMMARS.first, :compact)
    needed = search(tables, automaton, %w[N N], POLICIES.first, true).configurations
    { needed => :selected, needed - 1 => :exhausted }.each do |limit, status|
      policy = Ibex::Runtime::RepairPolicy.new(max_configurations: limit)
      assert_equal status, search(tables, automaton, %w[N N], policy, true).status
    end
  end

  private

  def build(rules, table)
    source = "class RepairSearchTarget\ntoken N\nrule\n#{rules}\nend\n"
    ast = Ibex::Frontend::Parser.new(source, file: "repair.y").parse
    automaton = Ibex::LALR::Builder.new(Ibex::Normalizer.new(ast).normalize).build
    namespace = Module.new
    namespace.module_eval(Ibex::Codegen::Ruby.new(automaton, table: table).generate, "repair.rb", 1)
    [automaton, namespace.const_get(:RepairSearchTarget).parser_tables]
  end

  # The parser searches for a repair when it has read a token that is an error.
  def wrong_start?(automaton, tokens, complete)
    machine = Ibex::Equiv::Machine.new(automaton, entry: "s", max_actions: 10_000, max_stack: 256)
    return machine.push(machine.start, tokens.first).status == :error if tokens.any?

    !complete || machine.finish(machine.start).status == :error
  end

  def names(automaton) = automaton.grammar.terminals.reject(&:reserved).map(&:name)

  def search(tables, automaton, tokens, policy, complete)
    inputs = tokens.map { |name| input(automaton.grammar.symbol(name).id, name) }
    inputs << input(0, "$eof") if complete
    Ibex::Runtime::RepairSearch.new(tables, policy, inputs, complete: complete).search_result([0])
  end

  def input(id, name) = Input.new(token_id: id, value: nil, location: nil, token_name: name)

  def edits(plan) = plan.edits.map { |edit| [edit.kind, edit.position, edit.token_name] }

  def best(automaton, tokens, policy, complete)
    exhaustive = Exhaustive.new(automaton, tokens, policy, complete)
    found = exhaustive.run
    return [:selected, found.min_by { |edits| priority(automaton, policy, edits) }] if found.any?

    [exhaustive.missing ? :need_input : :not_found, nil]
  end

  def priority(automaton, policy, edits)
    costs = { insert: policy.insert_cost, delete: policy.delete_cost, replace: policy.replace_cost }
    [edits.sum { |kind, _, _| costs.fetch(kind) }, edits.count { |_, _, name| name == "N" },
     edits.map { |kind, position, name| [position, RANKS.fetch(kind), automaton.grammar.symbol(name).id] }]
  end
end
