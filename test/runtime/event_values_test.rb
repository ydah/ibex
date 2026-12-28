# frozen_string_literal: true

require_relative "../test_helper"

# Compares complete summaries, because consumers of the JSON Lines stream read them literally.
class RuntimeEventValuesTest < Minitest::Test
  SCALARS = {
    nil => nil, true => true, false => false, 3 => 3, 1.5 => 1.5, Float::INFINITY => "Infinity", "text" => "text",
    :name => "name", ((1 << 64) - 1) => (1 << 64) - 1,
    (1 << 64) => { "type" => "integer", "bits" => 65, "sign" => "positive" },
    -(1 << 70) => { "type" => "integer", "bits" => 70, "sign" => "negative" },
    Object.new => { "type" => "object", "class" => "Object" },
    Class.new.new => { "type" => "object", "class" => "<anonymous>" }
  }.freeze

  def test_scalars_and_objects_have_the_same_summary_everywhere
    SCALARS.each do |input, expected|
      assert_equal [expected], [summary(input)], input.inspect
      assert_equal [expected], [data("key" => input).fetch("key")], input.inspect
    end
    assert_equal "NaN", summary(Float::NAN)
  end

  def test_a_hash_value_keeps_its_keys_and_order
    assert_equal({ "type" => "hash", "entries" => [["a", 1], [2, ["b"]]] }, summary({ a: 1, 2 => [:b] }))
  end

  def test_event_data_keeps_nested_names
    object = Object.new

    assert_equal({ "a" => { "b" => [{ "c" => "d" }], "<Object>" => 1 } }, data(a: { "b" => [{ c: :d }], object => 1 }))
  end

  def test_only_sixteen_entries_are_kept
    sixteen = (1..16).to_h { |number| [number.to_s, number] }
    seventeen = sixteen.merge("17" => 17)

    assert_equal({ "type" => "hash", "entries" => sixteen.to_a }, summary(sixteen))
    assert_equal({ "type" => "hash", "entries" => sixteen.to_a, "omitted" => 1 }, summary(seventeen))
    assert_equal sixteen.values + [{ "omitted" => 1 }], summary(seventeen.values)
    assert_equal({ "nested" => sixteen.merge("omitted" => 1) }, data("nested" => seventeen))
    assert_equal sixteen, data(seventeen)
  end

  def test_deep_values_are_cut
    deep = { "unavailable" => "depth" }

    assert_equal [[[1]]], summary([[[1]]])
    assert_equal [[[deep, deep]]], summary([[[[1], {}]]])
    hash = ->(value) { { "type" => "hash", "entries" => [["k", value]] } }
    assert_equal hash[hash[hash[deep]]], summary({ k: { k: { k: { k: 1 } } } })
    assert_equal hash[deep], summary([[{ k: [1] }]]).dig(0, 0)
    key = { "type" => "hash", "entries" => [[[[deep]], 1]] }
    assert_equal key, summary({ [[[1]]] => 1 })
  end

  def test_event_data_may_be_deeper_than_a_summary
    array = data("a" => nest(17) { |value| [value] }).fetch("a")
    hash = data("a" => nest(17) { |value| { b: value } }).fetch("a")

    assert_equal({ "unavailable" => "depth" }, nest(16, array, &:first))
    assert_equal({ "unavailable" => "depth" }, nest(16, hash) { |value| value.fetch("b") })
    assert_equal 1, nest(15, data("a" => nest(15) { |value| [value] }).fetch("a"), &:first)
  end

  def test_a_hash_that_contains_itself_is_a_cycle_but_a_repeated_value_is_not
    hash = {}
    hash["self"] = hash
    shared = { "x" => 1 }
    cycle = { "cycle" => true }

    assert_equal({ "type" => "hash", "entries" => [["self", cycle]] }, summary(hash))
    assert_equal({ "top" => { "self" => cycle } }, data("top" => hash))
    assert_equal({ "top" => [shared, shared] }, data("top" => [shared, shared]))
  end

  def test_long_text_is_cut_between_characters
    assert_equal "a" * 256, summary("a" * 256)
    assert_equal "#{'a' * 253}…", summary("a" * 257)
    assert_equal "#{'a' * 252}…", summary("#{'a' * 252}ああ")
    assert_equal "#{'あ' * 84}…", summary("あ" * 2_000)
  end

  def test_locations_may_be_hashes_with_either_kind_of_key_or_missing
    assert_nil Ibex::Runtime::EventSanitizer.location(nil)
    location = { line: 1, "column" => 2, other: 3 }
    assert_equal({ "line" => 1, "column" => 2 }, Ibex::Runtime::EventSanitizer.location(location))
    assert_equal({ "line" => 5 }, Ibex::Runtime::EventSanitizer.location(Struct.new(:line).new(5)))
  end

  private

  def summary(value) = Ibex::Runtime::EventSanitizer.value(value)
  def data(value) = Ibex::Runtime::Event.new(type: :shift, sequence: 1, data: value).data

  def nest(levels, value = 1, &step)
    levels.times.reduce(value) { |result, _| step.call(result) }
  end
end
