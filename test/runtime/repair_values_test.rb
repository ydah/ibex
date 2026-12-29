# frozen_string_literal: true

require_relative "../test_helper"
require "ibex/runtime/cst"

# The values that describe a repair check their members and never change.
class RepairValuesTest < Minitest::Test
  EDIT = { kind: :insert, position: 0, token_id: 2, token_name: "A", cost: 1 }.freeze

  def test_the_policy_checks_every_limit
    names = %i[insert_cost delete_cost replace_cost max_cost max_configurations max_lookahead success_shifts max_stack]
    names.product([0, -1, 1.0, nil]) do |name, value|
      assert_error("#{name} must be a positive integer") { Ibex::Runtime::RepairPolicy.new(**{ name => value }) }
    end
    assert_error("success_shifts must not exceed max_lookahead") { policy(3, 2) }
    assert_equal([2, 2], policy(2, 2).then { |value| [value.success_shifts, value.max_lookahead] })
  end

  def test_an_edit_checks_its_members
    assert_error("unknown repair edit :move") { edit(kind: :move) }
    assert_error("repair edit position must be nonnegative") { edit(position: -1) }
    assert_error("repair edit cost must be positive") { edit(cost: 0) }
    assert_equal EDIT, edit.to_h
    assert [edit, edit.to_h, edit.token_name].all?(&:frozen?)
  end

  def test_a_plan_adds_the_costs_of_its_edits
    edits = [edit, edit(kind: :replace, position: 3, cost: 2)]
    plan = Ibex::Runtime::RepairPlan.new(edits: edits, configurations: 7)

    assert_equal({ cost: 3, configurations: 7, edits: edits.map(&:to_h) }, plan.to_h)
    assert [plan, plan.edits, plan.to_h, plan.to_h.fetch(:edits)].all?(&:frozen?)
    assert_error("repair plan must contain an edit") { Ibex::Runtime::RepairPlan.new(edits: [], configurations: 1) }
  end

  def test_a_search_has_a_plan_exactly_when_it_selects_one
    plan = Ibex::Runtime::RepairPlan.new(edits: [edit], configurations: 1)
    %i[selected need_input exhausted not_found].product([plan, nil]) do |status, given|
      if (status == :selected) == !given.nil?
        assert_equal status == :selected, search(status, given, 0).selected?
      else
        assert_error("selected repair search status and plan must agree") { search(status, given, 0) }
      end
    end
    assert_error("unknown repair search status :other") { search(:other, nil, 0) }
    [-1, 1.0, nil].each do |count|
      assert_error("repair search configurations must be nonnegative") { search(:not_found, nil, count) }
    end
  end

  def test_an_input_keeps_the_deleted_inputs_in_source_order
    first, second, third = %w[A B C].each_with_index.map do |name, id|
      Ibex::Runtime::RepairInput.new(token_id: id, token_name: name, value: name.downcase, location: id)
    end

    assert_same third, third.after_deleted([])
    joined = third.after_deleted([second]).after_deleted([first])
    assert_equal [2, "C", "c", 2, [first, second]],
                 [joined.token_id, joined.token_name, joined.value, joined.location, joined.deleted]
    assert_equal [true, false], [first.eof?, second.eof?]
  end

  def test_the_token_memo_checks_its_members
    token = Ibex::Runtime::CST::GreenToken.new(kind: 1, text: "ab")
    build = lambda do |offsets, states|
      Ibex::Runtime::CST::TokenMemo.new(tokens: [token, token], offsets: offsets, states: states)
    end

    [[[0], %i[a b]], [[0, 2], [:a]], [[0], [:a]]].each do |offsets, states|
      assert_error("token memo arrays must have equal lengths") { build.call(offsets, states) }
    end
    assert_error("token memo offsets must be ordered") { build.call([1, 0], %i[a b]) }
    assert_equal [0, 0], build.call([0, 0], %i[a b]).offsets
    memo = build.call([0, 2], %i[a b])
    damaged = (0..6).map do |start|
      memo.damage_index([Ibex::Runtime::CST::TextEdit.new(start: start, delete_length: 0, insert_text: "x")])
    end
    assert_equal [0, 0, 1, 1, 1, 1, 1], damaged
    assert_nil memo.damage_index([])
  end

  private

  def edit(**changes) = Ibex::Runtime::RepairEdit.new(**EDIT, **changes)

  def policy(shifts, lookahead) = Ibex::Runtime::RepairPolicy.new(success_shifts: shifts, max_lookahead: lookahead)

  def search(status, plan, configurations)
    Ibex::Runtime::RepairSearchResult.new(status: status, plan: plan, configurations: configurations)
  end

  def assert_error(message, &block)
    assert_equal message, assert_raises(ArgumentError, &block).message
  end
end
