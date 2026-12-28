# frozen_string_literal: true

require_relative "test_helper"

class LocationTest < Minitest::Test
  def test_is_immutable_and_joins_text_and_byte_ranges
    first = Ibex::Location.new(
      file: "source.rb", line: 2, column: 3, end_column: 5,
      start_byte: 10, end_byte: 12, source_line: "α + β"
    )
    last = Ibex::Location.new(
      file: "source.rb", line: 4, column: 1, end_line: 4, end_column: 2,
      start_byte: 30, end_byte: 31
    )

    joined = first.join(last)

    assert_predicate first, :frozen?
    assert_equal [2, 3, 4, 2], [joined.line, joined.column, joined.end_line, joined.end_column]
    assert_equal [10, 31], [joined.start_byte, joined.end_byte]
    assert_equal "α + β", joined.source_line
    assert_equal joined.to_h, Ibex::Location.join([last, first]).to_h
  end

  def test_validates_ranges_and_files
    assert_raises(ArgumentError) { Ibex::Location.new(line: 0, column: 1) }
    assert_raises(ArgumentError) { Ibex::Location.new(line: 2, column: 2, end_line: 1) }
    assert_raises(ArgumentError) { Ibex::Location.join([]) }

    first = Ibex::Location.new(file: "one", line: 1, column: 1)
    second = Ibex::Location.new(file: "two", line: 1, column: 1)
    assert_raises(ArgumentError) { first.join(second) }
  end

  def test_a_join_covers_both_ranges_and_nothing_more
    ranges = [[1, 1], [1, 2], [1, 3], [2, 1], [2, 2], [3, 1]].each_with_index.to_a.repeated_combination(2)
    locations = ranges.map { |(start, first), (finish, last)| location(start, finish, first, last) }

    locations.product(locations) do |left, right|
      joined = left.join(right)

      assert_equal [starts(left), starts(right)].min, starts(joined)
      assert_equal [ends(left), ends(right)].max, ends(joined)
    end
    locations.each { |value| assert_equal starts(value) == ends(value), value.empty?, value.to_h.inspect }
  end

  def test_the_byte_offsets_are_optional
    whole = location([1, 1], [1, 3], 0, 2)
    [[nil, nil], [0, nil], [nil, 2]].each do |first, last|
      partial = location([1, 1], [1, 3], first, last)
      [whole.join(partial), partial.join(whole)].each do |joined|
        assert_equal [[first && 0], [last && 2]], [[joined.start_byte], [joined.end_byte]]
      end
      assert_empty location([1, 1], [1, 1], first, last)
      refute_empty partial
    end
    refute_empty location([1, 1], [1, 1], 0, 2)
    [[-1, nil], [nil, -1], [2, 1], ["0", nil]].each do |first, last|
      assert_raises(ArgumentError) { location([1, 1], [1, 3], first, last) }
    end
  end

  private

  def location(start, finish, first, last)
    Ibex::Location.new(line: start.first, column: start.last, end_line: finish.first, end_column: finish.last,
                       start_byte: first, end_byte: last)
  end

  def starts(location) = [location.line, location.column, location.start_byte]
  def ends(location) = [location.end_line, location.end_column, location.end_byte]
end
