require_relative "test_helper"
require_relative "harness_runner"

# Sqlx::Trace::QuerySummary (core) — the low-cardinality DB span summary
# without SQL values or comments. The summary follows the OTel shape:
# operation and target pairs in the order the statement names them.
class SqlxQuerySummaryTest < TestBase
  def assert_equal(expected, actual)
    raise("expected #{expected.inspect}, got #{actual.inspect}") unless expected == actual
  end

  def assert_summary(expected, sql, system = "sqlite")
    assert_equal expected, Sqlx::Trace::QuerySummary.summary(sql, system)
  end

  # SELECT keeps the operation and the table after FROM. Quoted names keep
  # their quotes; the operation keeps the caller's case.
  def test_select_reports_the_target
    assert_summary "SELECT \"posts\"", "SELECT * FROM \"posts\""
    assert_summary "SELECT posts", "SELECT * FROM posts WHERE id = ?"
    assert_summary "SELECT", "SELECT 1"
    assert_summary "SELECT café", "SELECT * FROM café"
    assert_summary "select posts", "select * from posts"
  end

  # INSERT, UPDATE, and DELETE report their target table.
  def test_dml_reports_the_target
    assert_summary "INSERT posts", "INSERT INTO posts (id) VALUES (?)"
    assert_summary "UPDATE posts", "UPDATE posts SET title = ?"
    assert_summary "DELETE posts", "DELETE FROM posts WHERE id = ?"
    assert_summary "UPDATE posts", "UPDATE OR REPLACE posts SET title = ?"
  end

  # A DML statement that embeds a SELECT keeps both operations.
  def test_insert_select_keeps_both_operations
    assert_summary "INSERT shipping_details SELECT orders",
      "INSERT INTO shipping_details (id) SELECT id FROM orders"
  end

  # A FROM list and each JOIN target are part of the summary; a function
  # target keeps its name without its argument list.
  def test_from_lists_and_joins_report_each_target
    assert_summary "SELECT songs artists", "SELECT * FROM songs, artists WHERE songs.id = artists.id"
    assert_summary "SELECT t1 t2 t3",
      "SELECT * FROM t1 LEFT JOIN t2 ON t1.id = t2.id JOIN t3 ON t2.id = t3.id"
    assert_summary "SELECT json_each", "SELECT * FROM json_each(?)"
  end

  # A FROM subquery contributes its own SELECT and tables. A scalar subquery
  # in the select list is skipped, so it cannot hide the outer table.
  def test_subqueries_keep_their_targets
    assert_summary "SELECT SELECT posts",
      "SELECT * FROM (SELECT * FROM posts) AS recent"
    assert_summary "SELECT SELECT inner1 inner2",
      "SELECT * FROM (SELECT * FROM inner1 JOIN inner2 ON inner1.id = inner2.id) AS sub"
    assert_summary "SELECT users",
      "SELECT (SELECT max(id) FROM posts) AS m FROM users"
  end

  # WITH is a clause, not an operation. The CTE body and the main statement
  # both contribute their operations and targets.
  def test_cte_reports_the_cte_and_main_statement
    assert_summary "SELECT posts SELECT recent",
      "WITH recent AS (SELECT * FROM posts) SELECT * FROM recent"
  end

  # String literals and comments never become an operation or target.
  def test_literals_and_comments_never_reach_the_summary
    assert_summary "SELECT posts", "SELECT ' FROM secret' AS x FROM posts"
    assert_summary "SELECT posts", "SELECT * FROM posts /* FROM fake */"
    assert_summary "SELECT posts", "-- lead\nSELECT * FROM posts"
    assert_summary "INSERT posts", "INSERT INTO posts (name) VALUES ('FROM secret')"
    assert_summary "SELECT posts", "SELECT $$FROM secret$$ FROM posts", "postgresql"
    assert_summary "SELECT posts", "SELECT $tag$FROM secret$tag$ FROM posts", "postgresql"
  end

  # Quoted identifiers keep their quotes and schema qualification.
  def test_quoted_identifiers_keep_their_form
    assert_summary "SELECT \"public\".\"posts\"", "SELECT * FROM \"public\".\"posts\""
    assert_summary "SELECT [my table]", "SELECT * FROM [my table]"
    assert_summary "SELECT `my``table`", "SELECT * FROM `my``table`"
  end

  # Each statement contributes its own summary; the separator keeps them
  # distinguishable.
  def test_multiple_statements_keep_their_order
    assert_summary "SELECT t1; INSERT t2", "SELECT * FROM t1; INSERT INTO t2 VALUES (1)"
  end

  # A statement whose first operation is unknown has no summary; the caller
  # falls back to the DB system name.
  def test_unknown_or_empty_statement_has_no_summary
    assert_summary nil, "THIS IS NOT SQL"
    assert_summary nil, "SHOW TABLES"
    assert_summary nil, ""
    assert_summary nil, "   "
  end

  # Other statement shapes this runtime accepts still report an operation
  # and target where the shape names one.
  def test_other_operations_report_their_target
    assert_summary "MERGE posts", "MERGE INTO posts USING src ON src.id = posts.id", "postgresql"
    assert_summary "CALL refresh_posts", "CALL refresh_posts()"
    assert_summary "TRUNCATE posts", "TRUNCATE TABLE posts"
    assert_summary "REPLACE posts", "REPLACE INTO posts (id) VALUES (1)"
    assert_summary "PRAGMA", "PRAGMA table_info(posts)"
  end

  # The summary stops at 255 characters without cutting a target in half.
  def test_summary_is_capped_without_cutting_a_target
    tables = ""
    i = 1
    while i <= 100
      tables = tables + (i == 1 ? "" : ", ") + "t" + i.to_s
      i += 1
    end
    summary = Sqlx::Trace::QuerySummary.summary("SELECT * FROM " + tables, "sqlite")
    assert_equal true, summary.length <= 255
    assert_equal true, summary.start_with?("SELECT ")

    long_name = ""
    i = 0
    while i < 300
      long_name = long_name + "a"
      i += 1
    end
    long_summary = Sqlx::Trace::QuerySummary.summary("SELECT * FROM \"" + long_name + "\"", "sqlite")
    assert_equal "SELECT", long_summary
  end

  # The public entry rejects a non-String instead of turning it into a label.
  def test_summary_requires_a_string
    begin
      Sqlx::Trace::QuerySummary.summary(nil, "sqlite")
      raise("expected ArgumentError")
    rescue ArgumentError => error
      assert_equal "QuerySummary expects a String, got NilClass", error.message
    end
  end
end

FixtureRunner.run(SqlxQuerySummaryTest, [
  "test_select_reports_the_target",
  "test_dml_reports_the_target",
  "test_insert_select_keeps_both_operations",
  "test_from_lists_and_joins_report_each_target",
  "test_subqueries_keep_their_targets",
  "test_cte_reports_the_cte_and_main_statement",
  "test_literals_and_comments_never_reach_the_summary",
  "test_quoted_identifiers_keep_their_form",
  "test_multiple_statements_keep_their_order",
  "test_unknown_or_empty_statement_has_no_summary",
  "test_other_operations_report_their_target",
  "test_summary_is_capped_without_cutting_a_target",
  "test_summary_requires_a_string"
])
