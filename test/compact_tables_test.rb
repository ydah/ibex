# frozen_string_literal: true

require_relative "test_helper"

class CompactTablesTest < Minitest::Test
  def test_compact_table_can_skip_the_dense_layout
    compact = Ibex::Tables::Compact.build([{ 1 => :value }], dense: false)

    assert_nil compact.dense_values
    assert_nil compact.dense_width
    assert_equal :value, compact.lookup(0, 1)
  end

  def test_compact_tables_bound_optional_dense_layouts
    column = Ibex::Tables::Compact::DENSE_CELL_LIMIT
    compact = Ibex::Tables::Compact.build([{ column => :value }])
    actions = Ibex::Tables::CompactActions.build([{ column => [:accept] }])

    assert_nil compact.dense_values
    assert_nil compact.dense_width
    assert_nil actions.dense_codes
    assert_nil actions.column_count
    assert_equal :value, compact.lookup(0, column)
    assert_equal [:accept], actions.lookup(0, column)
  end

  def test_a_row_is_placed_after_a_long_run_of_used_cells
    wide = Array.new(80) { |row| Array.new(1_000) { |column| [column, row] }.to_h }
    compact = Ibex::Tables::Compact.build([*wide, { 0 => :last }], dense: false)

    assert_equal 80_000, compact.offsets.last
    assert_equal :last, compact.lookup(80, 0)
    assert_equal 65, compact.lookup(65, 536)
  end

  def test_the_dense_width_is_checked_and_bounded
    layout = { offsets: [0, 1], values: %i[a b], checks: [0, 1], row_count: 2 }

    assert_raises(ArgumentError) { Ibex::Tables::Compact.new(**layout, dense_width: 0) }
    half = Ibex::Tables::Compact::DENSE_CELL_LIMIT / 2
    assert_equal 2 * half, Ibex::Tables::Compact.new(**layout, dense_width: half).dense_values.length
    assert_nil Ibex::Tables::Compact.new(**layout, dense_width: half + 1).dense_values
  end
end
