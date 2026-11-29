require_relative "test_helper"
require_relative "harness_runner"

# Sqlx::QuerySummary (core) — the low-cardinality operation and collection
# used in DB span names, without SQL values.
class SqlxQuerySummaryTest < TestBase
  def assert_equal(expected, actual)
    raise("expected #{expected.inspect}, got #{actual.inspect}") unless expected == actual
  end

  # SELECT keeps the first collection after FROM, quoted or unquoted.
  def test_select_reports_the_collection
    assert_equal [ "SELECT", "posts" ], Sqlx::QuerySummary.parse("SELECT * FROM \"posts\"")
    assert_equal [ "SELECT", "posts" ], Sqlx::QuerySummary.parse("SELECT * FROM posts WHERE id = ?")
    assert_equal [ "SELECT", "" ], Sqlx::QuerySummary.parse("SELECT 1")
  end

  # INSERT, UPDATE, and DELETE report their target table.
  def test_dml_reports_the_target_table
    assert_equal [ "INSERT", "posts" ], Sqlx::QuerySummary.parse("INSERT INTO posts (id) VALUES (?)")
    assert_equal [ "UPDATE", "posts" ], Sqlx::QuerySummary.parse("UPDATE posts SET title = ?")
    assert_equal [ "DELETE", "posts" ], Sqlx::QuerySummary.parse("DELETE FROM posts WHERE id = ?")
  end

  # A subquery before the outer FROM leaves the collection empty rather than
  # naming an inner table.
  def test_subquery_reports_the_operation_only
    assert_equal [ "SELECT", "" ], Sqlx::QuerySummary.parse("SELECT * FROM (SELECT * FROM posts) AS recent")
    assert_equal [ "WITH", "" ], Sqlx::QuerySummary.parse("WITH recent AS (SELECT * FROM posts) SELECT * FROM recent")
  end

  # A statement that is not SQL becomes UNKNOWN instead of putting a value or
  # typo into a span name.
  def test_unknown_statement_is_unknown
    assert_equal [ "UNKNOWN", "" ], Sqlx::QuerySummary.parse("SHOW TABLES")
    assert_equal [ "UNKNOWN", "" ], Sqlx::QuerySummary.parse("THIS IS NOT SQL")
  end
end

FixtureRunner.run(SqlxQuerySummaryTest, [
  "test_select_reports_the_collection",
  "test_dml_reports_the_target_table",
  "test_subquery_reports_the_operation_only",
  "test_unknown_statement_is_unknown"
])
