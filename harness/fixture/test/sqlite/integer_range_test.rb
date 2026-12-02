require_relative "../test_helper"
require_relative "../harness_runner"
require_relative "../test_database"

# SQLite stores INTEGER as a signed 64-bit value. Both the raw row read and
# the model record build go through the adapter's dynamic column read, so a
# value past 2^31 must arrive whole instead of wrapped to 32 bits.
class IntegerRangeTest < TestBase
  def setup
    TestDatabase.configure!("integer_range")
    TestDatabase.drop_tables!("integer_range_samples")
    TestDatabase.exec("CREATE TABLE integer_range_samples (id INTEGER PRIMARY KEY, value INTEGER NOT NULL, flag INTEGER)")
    TestDatabase.exec(
      "INSERT INTO integer_range_samples (id, value, flag) VALUES " \
      "(1, 2147483647, 1), (2, 2147483648, 0), (3, 9223372036854775807, 1), " \
      "(4, -2147483648, 0), (5, -2147483649, 1), (6, -9223372036854775808, 0)"
    )
  end

  def assert_equal(expected, actual)
    raise("expected #{expected.inspect}, got #{actual.inspect}") unless expected == actual
  end

  # Both signed 32-bit edges and both signed 64-bit edges survive the raw row
  # read.
  def test_reads_the_full_64_bit_range
    rows = Sqlx::Base.rows_by_sql("SELECT value FROM integer_range_samples ORDER BY id")
    expected = [
      2147483647,
      2147483648,
      9223372036854775807,
      -2147483648,
      -2147483649,
      -9223372036854775808
    ]
    assert_equal expected, rows.map { |row| row["value"] }
  end

  # The model record build reads through the same dynamic path; the widened
  # integer must leave the boolean 1/0 conversion intact.
  def test_model_keeps_boolean_flags
    rows = IntegerRangeModel.find_by_sql("SELECT id, value, flag FROM integer_range_samples ORDER BY id")
    assert_equal true, rows[0].flag
    assert_equal false, rows[1].flag
    assert_equal true, rows[2].flag
    assert_equal false, rows[3].flag
    assert_equal true, rows[4].flag
    assert_equal false, rows[5].flag
  end
end

# The record model for the range table: the default from_row converts the
# declared flag column from its stored 1/0, which the widened integer read
# must leave intact.
class IntegerRangeModel < Sqlx::Base
  def self.table_name = "integer_range_samples"
  def self.only_columns = [:id, :value, :flag]
  def self.boolean_columns = %w[flag]

  def flag = read_attribute(:flag)
end

FixtureRunner.run(IntegerRangeTest, [
  "test_reads_the_full_64_bit_range",
  "test_model_keeps_boolean_flags"
])
