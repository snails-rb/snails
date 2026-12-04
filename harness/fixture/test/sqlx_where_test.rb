require_relative "support/sqlx_test_base"

# Sqlx::Base where-clause contracts — escaping, operators, arrays, nulls, and time binding.
class SqlxWhereTest < SqlxTestBase
  # where_clause translates nil to IS NULL — the branch a
  # hand-rolled copy tends to drop, silently missing NULL rows.
  def test_where_clause_nil_is_null
    assert_equal "name IS NULL", SqlxCaptureModel.where_clause({ name: nil })
  end

  # The has-value side of the same question: the operator hash's null
  # test renders IS NOT NULL, rides the same AND chain as every other
  # condition, and reads as the SQL it produces.
  def test_where_clause_is_not_null
    assert_equal "tag IS NOT NULL",
                 SqlxCaptureModel.where_clause({ tag: { is_not: nil } })
    assert_equal "id = 2 AND tag IS NOT NULL",
                 SqlxCaptureModel.where_clause({ id: 2, tag: { is_not: nil } })
  end

  # Values never land in the SQL raw: integers through escape_int,
  # everything else through escape_string.
  def test_where_clause_escapes_values
    assert_equal "id = 3", SqlxCaptureModel.where_clause({ id: 3 })
    assert_equal "name = 'alpha'", SqlxCaptureModel.where_clause({ name: "alpha" })
  end

  # A boolean condition renders the adapter's spelling: SQLite stores
  # true/false as 1/0, while PostgreSQL's escape path quotes the value
  # ('1'/'0') so the integer column comparison stays valid.
  def test_where_clause_boolean_renders_the_adapter_spelling
    if TestDatabase.pg?
      assert_equal "flag = '1'", SqlxCaptureModel.where_clause({ flag: true })
      assert_equal "flag = '0'", SqlxCaptureModel.where_clause({ flag: false })
      assert_equal "flag IN ('1', '0')", SqlxCaptureModel.where_clause({ flag: [true, false] })
    else
      assert_equal "flag = 1", SqlxCaptureModel.where_clause({ flag: true })
      assert_equal "flag = 0", SqlxCaptureModel.where_clause({ flag: false })
      assert_equal "flag IN (1, 0)", SqlxCaptureModel.where_clause({ flag: [true, false] })
    end
  end

  # Multiple conditions join with AND in hash order.
  def test_where_clause_joins_with_and
    assert_equal "id = 2 AND name IS NULL",
                 SqlxCaptureModel.where_clause({ id: 2, name: nil })
  end

  # An empty hash has no clause to build — raises instead of an
  # empty fragment splicing into a WHERE-less SELECT.
  def test_where_clause_empty_raises
    begin
      SqlxCaptureModel.where_clause({})
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Sqlx::Base.where_clause"
  end

  # An Array condition translates to membership: one escaped
  # element per entry, by the same per-type rules as equality —
  # integers through escape_int, everything else through
  # escape_string, mixed element types allowed element by element.
  def test_where_clause_array_membership
    assert_equal "id IN (1, 2, 3)", SqlxCaptureModel.where_clause({ id: [1, 2, 3] })
    assert_equal "name IN ('alpha', 'beta')",
                 SqlxCaptureModel.where_clause({ name: ["alpha", "beta"] })
    assert_equal "id IN (1, '2')", SqlxCaptureModel.where_clause({ id: [1, "2"] })
  end

  # Elements are data like any other value: the quote doubling runs
  # per element, never into the SQL raw.
  def test_where_clause_array_escapes_elements
    assert_equal "name IN ('it''s', 'a\\b')",
                 SqlxCaptureModel.where_clause({ name: ["it's", "a\\b"] })
  end

  # A Time condition renders in the runtime's stored form — the same
  # form the adapter binds a Time in. It used to render `Time#to_s`,
  # which is a different string: the condition then matched no stored
  # row and answered "nothing" instead of failing.
  def test_where_clause_time_renders_the_stored_form
    at = Time.utc(2026, 10, 5, 17, 32, 2, 443000)
    assert_equal "seen_at = '2026-10-05 17:32:02.443000'",
                 SqlxCaptureModel.where_clause({ seen_at: at })
  end

  # The clause matches the stored row: the literal and the stored form
  # are the same text, so the condition finds the row it names.
  def test_where_clause_time_matches_a_stored_row
    rows = Sqlx::Base.rows_by_sql("SELECT name FROM declared_samples WHERE " +
                                   Sqlx::Base.where_clause({ seen_at: Time.utc(2026, 10, 6, 8, 0, 0) }))
    assert_equal 1, rows.length
    assert_equal "alpha", rows[0]["name"]
  end

  # Membership joins the other predicates with AND, in hash order —
  # the clause body stays one flat AND chain.
  def test_where_clause_array_joins_with_and
    assert_equal "tag IS NULL AND id IN (2, 3)",
                 SqlxCaptureModel.where_clause({ tag: nil, id: [2, 3] })
  end

  # An empty array has no membership to build — IN () is not SQL,
  # so raising beats a driver syntax error or an invented translation.
  def test_where_clause_array_empty_raises
    begin
      SqlxCaptureModel.where_clause({ id: [] })
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Sqlx::Base.where_clause"
  end

  # A nil element would half-answer as neither IS NULL nor a match
  # (IN (NULL, ...) is UNKNOWN for every row) — raises instead of a
  # translation that quietly drops the null rows.
  def test_where_clause_array_nil_element_raises
    begin
      SqlxCaptureModel.where_clause({ id: [1, nil] })
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Sqlx::Base.where_clause"
  end

  # The operator-hash comparison: one predicate per whitelisted
  # operator, bounds rendered like equality — a Time in the stored
  # form, a number bare — and the chain stays one flat AND. This is
  # the range comparison the conditions contract can carry here: a
  # Range value with a Time bound cannot be built by this runtime
  # (spinel refuses it), and this form needs no Range object at all.
  def test_where_clause_comparison_predicates
    at = Time.utc(2026, 10, 6, 8, 0, 0)
    assert_equal "seen_at < '2026-10-06 08:00:00.000000'",
                 SqlxCaptureModel.where_clause({ seen_at: { lt: at } })
    assert_equal "id >= 1 AND id <= 2",
                 SqlxCaptureModel.where_clause({ id: { gte: 1, lte: 2 } })
    assert_equal "tag IS NULL AND seen_at >= '2026-10-06 08:00:00.000000'",
                 SqlxCaptureModel.where_clause({ tag: nil, seen_at: { gte: at } })
    # The bound type rides the same quote as equality: a number stays
    # bare, a String escapes and quotes, and a span of Strings is a
    # lexicographic range.
    assert_equal "id >= 1.5",
                 SqlxCaptureModel.where_clause({ id: { gte: 1.5 } })
    assert_equal "name >= 'be' AND name < 'c'",
                 SqlxCaptureModel.where_clause({ name: { gte: "be", lt: "c" } })
    assert_equal "name >= 'it''s'",
                 SqlxCaptureModel.where_clause({ name: { gte: "it's" } })
  end

  # The comparison rides the shared clause into a real statement: the
  # strict bound at the stored row's own timestamp excludes it (the
  # boundary is not less than itself), a cutoff a second later
  # includes it, and the inclusive bound matches at the boundary —
  # NULL stays out of every comparison.
  def test_where_clause_comparison_matches_stored_rows
    rows = Sqlx::Base.rows_by_sql("SELECT name FROM declared_samples WHERE " +
                                  Sqlx::Base.where_clause({ seen_at: { lt: Time.utc(2026, 10, 6, 8, 0, 0) } }))
    assert_equal 0, rows.length
    rows = Sqlx::Base.rows_by_sql("SELECT name FROM declared_samples WHERE " +
                                  Sqlx::Base.where_clause({ seen_at: { lt: Time.utc(2026, 10, 6, 8, 0, 1) } }))
    assert_equal 1, rows.length
    assert_equal "alpha", rows[0]["name"]
    rows = Sqlx::Base.rows_by_sql("SELECT name FROM declared_samples WHERE " +
                                  Sqlx::Base.where_clause({ seen_at: { gte: Time.utc(2026, 10, 6, 8, 0, 0) } }))
    assert_equal 1, rows.length
    assert_equal "alpha", rows[0]["name"]
    # A String bound compares lexicographically against the stored
    # text: everything from "beta" on (beta, gamma), strictly below
    # "beta" only alpha.
    rows = Sqlx::Base.rows_by_sql("SELECT name FROM samples WHERE " +
                                  Sqlx::Base.where_clause({ name: { gte: "beta" } }))
    assert_equal 2, rows.length
    rows = Sqlx::Base.rows_by_sql("SELECT name FROM samples WHERE " +
                                  Sqlx::Base.where_clause({ name: { lt: "beta" } }))
    assert_equal 1, rows.length
    assert_equal "alpha", rows[0]["name"]
  end

  # An operator outside the whitelist is a typo — raises at the entry,
  # not a comparison nobody meant rendered into the statement.
  def test_where_clause_comparison_unknown_operator_raises
    begin
      SqlxCaptureModel.where_clause({ id: { near: 3 } })
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Sqlx::Base.where_clause"
  end

  # An empty operator hash has no predicate to build — the condition
  # would vanish from the clause silently, so raises like the empty
  # conditions hash.
  def test_where_clause_comparison_empty_hash_raises
    begin
      SqlxCaptureModel.where_clause({ id: {} })
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Sqlx::Base.where_clause"
  end

  # A nil bound would render `< NULL` — a condition that matches
  # nothing — so raises instead of a quietly wrong clause.
  def test_where_clause_comparison_nil_bound_raises
    begin
      SqlxCaptureModel.where_clause({ id: { lt: nil } })
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Sqlx::Base.where_clause"
  end

  # A structured bound (a nested typo like { lt: { lte: 1 } }) would
  # stringify into the comparison — raises before quote ever sees it.
  def test_where_clause_comparison_nested_bound_raises
    begin
      SqlxCaptureModel.where_clause({ id: { lt: { lte: 1 } } })
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Sqlx::Base.where_clause"
  end

  # The null test is the only IS NOT form: SQL's IS NOT takes NULL
  # (and the boolean literals, out of this contract), so any other
  # bound is raises instead of rendering a comparison nobody meant.
  def test_where_clause_is_not_bound_raises
    begin
      SqlxCaptureModel.where_clause({ id: { is_not: 3 } })
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from where_clause with a non-nil is_not bound"
  end

  # A predicate belongs to a column, not to an IN list: an operator
  # hash as an element would stringify into a literal, so it raises.
  def test_where_clause_array_operator_hash_raises
    begin
      SqlxCaptureModel.where_clause({ id: [1, { is_not: nil }] })
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from where_clause with an operator hash in an IN list"
  end

  # The literal where_clause renderer keeps the value as written; only the
  # bound core entries cast. This is the escape hatch for caller SQL.
  def test_where_clause_does_not_cast_integer_columns
    assert_equal "id = '1-welcome'", SqlxCaptureModel.where_clause({ id: "1-welcome" })
  end
end

FixtureRunner.run(SqlxWhereTest, [
  "test_where_clause_nil_is_null",
  "test_where_clause_is_not_null",
  "test_where_clause_escapes_values",
  "test_where_clause_boolean_renders_the_adapter_spelling",
  "test_where_clause_joins_with_and",
  "test_where_clause_empty_raises",
  "test_where_clause_array_membership",
  "test_where_clause_array_escapes_elements",
  "test_where_clause_time_renders_the_stored_form",
  "test_where_clause_time_matches_a_stored_row",
  "test_where_clause_array_joins_with_and",
  "test_where_clause_array_empty_raises",
  "test_where_clause_array_nil_element_raises",
  "test_where_clause_comparison_predicates",
  "test_where_clause_comparison_matches_stored_rows",
  "test_where_clause_comparison_unknown_operator_raises",
  "test_where_clause_comparison_empty_hash_raises",
  "test_where_clause_comparison_nil_bound_raises",
  "test_where_clause_comparison_nested_bound_raises",
  "test_where_clause_is_not_bound_raises",
  "test_where_clause_array_operator_hash_raises",
  "test_where_clause_does_not_cast_integer_columns"
])
