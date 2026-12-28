# frozen_string_literal: true

require_relative "test_helper"

class DeltaReducerTest < Minitest::Test
  def test_minimizes_a_failure_without_reordering_items
    reducer = Ibex::DeltaReducer.new(max_trials: 100)
    result = reducer.minimize(%w[noise START middle END tail]) do |items|
      items.include?("START") && items.include?("END")
    end

    assert_equal %w[START END], result.items
    assert result.complete
    assert_operator result.trials, :<=, 100
    assert_equal 5, result.original_size
  end

  def test_returns_an_explicit_incomplete_result_at_the_trial_bound
    reducer = Ibex::DeltaReducer.new(max_trials: 2)
    result = reducer.minimize(%w[A B C D]) { |items| items.include?("A") }

    refute result.complete
    assert_equal 2, result.trials
  end

  def test_rejects_an_input_that_does_not_reproduce
    error = assert_raises(Ibex::Error) do
      Ibex::DeltaReducer.new(max_trials: 10).minimize(%w[A B]) { false }
    end

    assert_includes error.message, "does not reproduce"
  end

  def test_no_single_item_of_a_complete_result_can_be_removed
    random = Random.new(4)
    60.times do
      items = (0...random.rand(1..12)).to_a
      failure = random_failure(items, random)
      calls = 0
      result = Ibex::DeltaReducer.new.minimize(items) { |rest| (calls += 1) && failure.call(rest) }

      assert failure.call(result.items)
      assert_equal result.items.sort, result.items
      result.items.each { |item| refute failure.call(result.items - [item]) }
      assert_equal [true, calls, items.length], [result.complete, result.trials, result.original_size]

      limited = Ibex::DeltaReducer.new(max_trials: calls).minimize(items, &failure)
      assert_equal [true, result.items], [limited.complete, limited.items]
    end
  end

  def test_rejects_a_limit_or_a_call_that_cannot_work
    assert_raises(ArgumentError) { Ibex::DeltaReducer.new(max_trials: 0) }
    assert_raises(ArgumentError) { Ibex::DeltaReducer.new.minimize([1]) }
  end

  def test_scattered_items_fit_the_default_trial_limit
    needed = (0...1_000).step(33).to_a

    result = Ibex::DeltaReducer.new.minimize((0...1_000).to_a) { |items| (needed - items).empty? }

    assert result.complete
    assert_equal needed, result.items
  end

  private

  def random_failure(items, random)
    needed_sets = Array.new(3) { items.sample(random.rand(0..4), random: random) }
    any_length = random.rand(2).zero?
    lambda do |rest|
      rest == items || (needed_sets.any? { |needed| (needed - rest).empty? } && (any_length || rest.length.even?))
    end
  end
end
