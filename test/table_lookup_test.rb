# frozen_string_literal: true

require_relative "test_helper"

class TableLookupTest < Minitest::Test
  PACKED = Ibex::Tables::PackedIntegers
  ACTIONS = [[:accept], [:error], [:shift, 0], [:shift, 9], [:reduce, 0], [:reduce, 9]].freeze

  def test_every_cell_inside_and_around_a_value_table_is_the_cell_of_its_row
    each_shape do |random, shape|
      rows = shape.map do |columns|
        columns.to_h { |column| [column, [nil, 0, random.rand(1000)].sample(random: random)] }
      end
      built = Ibex::Tables::Compact.build(rows)
      packed = Ibex::Tables::Compact.packed(
        PACKED.encode(built.offsets), PACKED.encode(built.values), PACKED.encode(built.checks),
        row_count: rows.length, dense_width: built.dense_width
      )
      [built, packed].each do |table|
        assert_cells(rows, table)
        assert_dense(rows, table.dense_values, table.dense_width) { |value| value }
      end
    end
  end

  def test_every_cell_inside_and_around_an_action_table_is_the_cell_of_its_row
    each_shape do |random, shape|
      rows = shape.map { |columns| columns.to_h { |column| [column, ACTIONS.sample(random: random)] } }
      built = Ibex::Tables::CompactActions.build(rows)
      packed = Ibex::Tables::CompactActions.packed(
        PACKED.encode(built.offsets), PACKED.encode_signed(built.codes), PACKED.encode(built.checks),
        row_count: rows.length, column_count: built.column_count
      )
      [built, packed].each do |table|
        assert_cells(rows, table)
        assert_dense(rows, table.dense_codes, table.column_count) { |code| table.class.unpack(code) }
      end
    end
  end

  def test_a_large_table_has_no_dense_copy
    limit = Ibex::Tables::Compact::DENSE_CELL_LIMIT
    [[limit - 1, limit], [limit, nil]].each do |column, width|
      values = Ibex::Tables::Compact.build([{ column => 1 }])
      actions = Ibex::Tables::CompactActions.build([{ column => [:accept] }])
      assert_equal [width, width], [values.dense_values&.length, actions.dense_codes&.length]
      assert_equal [1, [:accept]], [values.lookup(0, column), actions.lookup(0, column)]
    end
  end

  def test_a_width_that_does_not_fit_the_cells_is_rejected
    [0, -1, 2].each do |width|
      assert_raises(ArgumentError) do
        Ibex::Tables::Compact.new(
          offsets: [0], values: [nil, nil, 1], checks: [nil, nil, 0], row_count: 1, dense_width: width
        )
      end
      assert_raises(ArgumentError) do
        Ibex::Tables::CompactActions.new(
          offsets: [0], codes: [nil, nil, 1], checks: [nil, nil, 0], row_count: 1, column_count: width
        )
      end
    end
    assert_raises(ArgumentError) { Ibex::Tables::CompactActions.packed("", "", "", row_count: 0, encoding: :other) }
    assert_raises(ArgumentError) do
      Ibex::Tables::CompactActions.new(offsets: [], codes: [], checks: [], row_count: 0, encoding: 1)
    end
  end

  def test_production_arrays_and_metadata_must_fit_together
    valid = { lhs_ids: [1], lengths: [0], actions: [nil], flags: [0] }
    invalid = [
      { lhs_ids: [] }, { lengths: [] }, { actions: [] }, { flags: [] },
      { lhs_ids: [-1] }, { lhs_ids: [nil] }, { lengths: ["1"] }, { actions: ["a"] },
      { flags: [32] }, { flags: [-1] }, { flags: [nil] }, { metadata: { 1 => {} } }, { metadata: { -1 => {} } },
      { metadata: { "0" => {} } }, { metadata: { 0 => [] } }, { metadata: { 0 => { lhs: 2 } } }
    ]
    invalid.each do |change|
      assert_raises(ArgumentError, change.inspect) { Ibex::Tables::CompactProductions.new(**valid, **change) }
    end
    assert_equal [{ lhs: 1, length: 0, action: nil, extra: 1 }],
                 Ibex::Tables::CompactProductions.new(**valid, metadata: { 0 => { extra: 1 } }).to_a
  end

  def test_production_flags_survive_a_round_trip
    names = { values_action: 1, borrowed_values_action: 2, location_action: 4, composition_action: 8 }
    flags = [0, 1, 3, 4, 5, 8, 12, 15]
    productions = flags.map do |value|
      { lhs: 1, length: 2, action: :act }.merge(names.select { |_, bit| value.anybits?(bit) }.transform_values { true })
    end
    table = Ibex::Tables::CompactProductions.build(productions)
    assert_equal productions, table.to_a
    assert_equal flags, table.flags
    positional = Ibex::Tables::CompactProductions.new(lhs_ids: [1], lengths: [2], actions: [:act], flags: [16])
    assert_equal [{ lhs: 1, length: 2, action: :act, positional_action: true }], positional.to_a
  end

  private

  def each_shape
    random = Random.new(1)
    [*[1, 3, 10, 300].product([0, 1, 5, 9]), [70_000, 3]].each do |width, count|
      yield random, Array.new(count) { Array.new(random.rand(0..[width, 6].min)) { random.rand(width) }.uniq }
    end
  end

  def assert_cells(rows, table)
    (-2..(rows.length + 1)).each do |row|
      expected = row.between?(0, rows.length - 1) ? rows[row] : {}
      assert_equal expected, table.row(row)
      [-70_000, -2, -1, 0, 1, 299, 300, 70_000, *rows.flat_map(&:keys)].each do |column|
        actual = table.lookup(row, column)
        assert actual == expected[column], "row #{row}, column #{column}: #{actual.inspect}"
      end
    end
  end

  def assert_dense(rows, cells, width)
    assert_equal rows.length * width, cells.length
    present = cells.each_index.reject { |index| cells[index].nil? }
    expected = rows.each_with_index.flat_map do |row, index|
      row.compact.map { |column, value| [(index * width) + column, value] }
    end
    assert_equal(expected.sort_by(&:first), present.map { |index| [index, yield(cells[index])] })
  end
end
