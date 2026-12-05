require_relative "support/sqlx_test_base"

# Sqlx::Base model write contracts — create, update, update_all, upsert_all, delete, and delete_all.
class SqlxModelWriteTest < SqlxTestBase
  # The id-taking write entries share the cast: a malformed String id fails
  # before the DELETE or UPDATE statement runs.
  def test_delete_rejects_a_non_decimal_string
    begin
      SqlxCaptureModel.delete!("1-welcome")
    rescue Sqlx::CastError
      return
    end
    raise "expected Sqlx::CastError from SqlxCaptureModel.delete!"
  end

  def test_update_rejects_a_non_decimal_string
    begin
      SqlxCaptureModel.update!("1-welcome", { name: "x" })
    rescue Sqlx::CastError
      return
    end
    raise "expected Sqlx::CastError from SqlxCaptureModel.update!"
  end

  # create! end to end: the attribute keys become the INSERT columns, the
  # declared timestamps fill themselves with ONE shared value, and the
  # call hands back the persisted row re-read by its id.
  def test_create_returns_persisted_record
    rec = SqlxWriteEntryModel.create!({ name: "alpha", email: "a@example.com" })
    assert_equal "alpha", rec.name
    assert_equal "a@example.com", rec.email
    assert_equal true, rec.id > 0
    assert_equal false, rec.created_at.nil?
    assert_equal false, rec.updated_at.nil?
    assert_equal rec.created_at, rec.updated_at
  end

  # A permit result carries String keys; create! normalizes them at the
  # model boundary instead of making the controller rewrite the keys.
  def test_create_accepts_string_keys
    rec = SqlxWriteEntryModel.create!({ "name" => "string", "email" => "string@example.com" })
    assert_equal "string", rec.name
    assert_equal "string@example.com", rec.email
  end

  # An explicit id is the id the caller wrote: the INSERT's RETURNING row
  # answers it, so a session last-insert value cannot answer for another
  # row (or fall out of the sequence entirely).
  def test_create_with_explicit_id_returns_that_row
    rec = SqlxWriteEntryModel.create!({ id: 4242, name: "explicit", email: "explicit@example.com" })
    assert_equal 4242, rec.id
    assert_equal "explicit", rec.name
  end

  # A timestamp the caller passes wins over the automatic timestamp —
  # the caller's value, not the clock's.
  def test_create_caller_timestamp_wins
    rec = SqlxWriteEntryModel.create!({ name: "pin", email: "p@example.com", created_at: "2020-01-01 00:00:00", updated_at: "2020-01-01 00:00:00" })
    assert_equal Time.utc(2020, 1, 1), rec.created_at
    assert_equal Time.utc(2020, 1, 1), rec.updated_at
  end

  # Empty attrs: there is no row to insert and no columns to name —
  # raises instead of an INSERT with an empty column list.
  def test_create_empty_attrs_raises
    begin
      SqlxWriteEntryModel.create!({})
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Sqlx::Base.create!"
  end

  # A UNIQUE violation raises RecordNotUnique — the bang rule:
  # a schema constraint is the validation this layer has, and the
  # exception reaches the caller instead of a row-less success.
  def test_create_unique_violation_raises_not_unique
    SqlxWriteEntryModel.create!({ name: "first", email: "dup@example.com" })
    begin
      SqlxWriteEntryModel.create!({ name: "second", email: "dup@example.com" })
    rescue Sqlx::RecordNotUnique
      return
    end
    raise "expected Sqlx::RecordNotUnique from Sqlx::Base.create!"
  end

  # Undeclared model: the declaration stubs raise before any SQL.
  def test_create_base_raises
    begin
      Sqlx::Base.create!({ name: "x" })
    rescue NotImplementedError
      return
    end
    raise "expected NotImplementedError from Sqlx::Base.create!"
  end

  # update! end to end: the attrs rewrite the row, the declared
  # updated_at fills itself, created_at is never touched, and the
  # call hands back the re-read row.
  def test_update_returns_persisted_record
    rec = SqlxWriteEntryModel.create!({ name: "before", email: "u@example.com" })
    updated = SqlxWriteEntryModel.update!(rec.id, { name: "after" })
    assert_equal "after", updated.name
    assert_equal "u@example.com", updated.email
    assert_equal rec.created_at, updated.created_at
    assert_equal false, updated.updated_at.nil?
  end

  # update! normalizes String keys at the model boundary too.
  def test_update_accepts_string_keys
    rec = SqlxWriteEntryModel.create!({ name: "before", email: "u@example.com" })
    updated = SqlxWriteEntryModel.update!(rec.id, { "name" => "after" })
    assert_equal "after", updated.name
    assert_equal "u@example.com", updated.email
  end

  # The timestamp is refreshed, not passed through: a stale updated_at is
  # replaced with the current db time on update!.
  def test_update_refreshes_updated_at
    rec = SqlxWriteEntryModel.create!({ name: "stale", email: "s@example.com", updated_at: "2020-01-01 00:00:00" })
    updated = SqlxWriteEntryModel.update!(rec.id, { name: "fresh" })
    assert_equal false, updated.updated_at == Time.utc(2020, 1, 1)
  end

  # A timestamp the caller passes wins over the automatic timestamp on
  # update! too.
  def test_update_caller_timestamp_wins
    rec = SqlxWriteEntryModel.create!({ name: "any", email: "t@example.com" })
    updated = SqlxWriteEntryModel.update!(rec.id, { name: "pinned", updated_at: "2021-02-03 04:05:06" })
    assert_equal Time.utc(2021, 2, 3, 4, 5, 6), updated.updated_at
  end

  # An unknown id raises: the 0-row UPDATE is silent, so the
  # re-read raises RecordNotFound instead of returning a record
  # that was never written.
  def test_update_unknown_id_raises
    begin
      SqlxWriteEntryModel.update!(999, { name: "ghost" })
    rescue Sqlx::RecordNotFound
      return
    end
    raise "expected Sqlx::RecordNotFound from Sqlx::Base.update!"
  end

  # Empty attrs: there is nothing to rewrite — a timestamp-only write
  # belongs to a dedicated entry, not this one.
  def test_update_empty_attrs_raises
    begin
      SqlxWriteEntryModel.update!(1, {})
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Sqlx::Base.update!"
  end

  # Undeclared model: the declaration stubs raise before any SQL.
  def test_update_base_raises
    begin
      Sqlx::Base.update!(1, { name: "x" })
    rescue NotImplementedError
      return
    end
    raise "expected NotImplementedError from Sqlx::Base.update!"
  end

  # update_all! end to end: every matching row changes, the return
  # is the affected-row count, and rows outside the conditions stay
  # where they were.
  def test_update_all_returns_affected_count
    SqlxWriteEntryModel.create!({ name: "a", email: "a@example.com" })
    SqlxWriteEntryModel.create!({ name: "b", email: "b@example.com" })
    SqlxWriteEntryModel.create!({ name: "c", email: "c@example.com" })
    changed = SqlxWriteEntryModel.update_all!({ name: ["a", "b"] }, { name: "archived" })
    assert_equal 2, changed
    rows = Sqlx::Base.rows_by_sql("SELECT name FROM write_entries ORDER BY id")
    assert_equal 3, rows.length
    assert_equal "archived", rows[0]["name"]
    assert_equal "archived", rows[1]["name"]
    assert_equal "c", rows[2]["name"]
  end

  # update_all! accepts String attribute keys through the same boundary
  # normalization as create! and update!.
  def test_update_all_accepts_string_keys
    SqlxWriteEntryModel.create!({ name: "a", email: "a@example.com" })
    changed = SqlxWriteEntryModel.update_all!({ name: "a" }, { "email" => "new@example.com" })
    assert_equal 1, changed
    row = Sqlx::Base.rows_by_sql("SELECT email FROM write_entries WHERE name = 'a'")[0]
    assert_equal "new@example.com", row["email"]
  end

  # The conditions contract carries the range comparison — the span
  # picks the rows on the same where_clause every reader uses, and
  # the boundary row stays out of the rewrite.
  def test_update_all_range_conditions
    changed = SqlxCaptureModel.update_all!({ id: { lt: 3 } }, { tag: "old" })
    assert_equal 2, changed
    rows = Sqlx::Base.rows_by_sql("SELECT tag FROM samples ORDER BY id")
    assert_equal "old", rows[0]["tag"]
    assert_equal "old", rows[1]["tag"]
    assert_equal nil, rows[2]["tag"]
  end

  # A caller-passed value is what lands — including a timestamp:
  # the binding contract is update!'s, so a Time (or its stored
  # spelling) is written exactly as given.
  def test_update_all_binds_caller_time
    rec = SqlxWriteEntryModel.create!({ name: "t", email: "t@example.com" })
    SqlxWriteEntryModel.update_all!({ id: rec.id }, { name: "pinned", updated_at: "2021-02-03 04:05:06" })
    rows = Sqlx::Base.rows_by_sql("SELECT name, updated_at FROM write_entries WHERE id = ?", [ rec.id ])
    assert_equal "pinned", rows[0]["name"]
    assert_equal "2021-02-03 04:05:06", rows[0]["updated_at"]
  end

  # No timestamp is set: rewriting a row leaves updated_at
  # exactly as it was — the caller moves it when it wants it moved.
  def test_update_all_does_not_update_updated_at
    SqlxWriteEntryModel.create!({ name: "n", email: "n@example.com", updated_at: "2021-02-03 04:05:06" })
    SqlxWriteEntryModel.update_all!({ name: "n" }, { name: "renamed" })
    rows = Sqlx::Base.rows_by_sql("SELECT name, updated_at FROM write_entries WHERE name = 'renamed'")
    assert_equal 1, rows.length
    assert_equal "2021-02-03 04:05:06", rows[0]["updated_at"]
  end

  # nil conditions mean the whole table: every row is rewritten and
  # the return is the full count — "every row" is the explicit nil,
  # never an empty hash.
  def test_update_all_nil_conditions_whole_table
    SqlxWriteEntryModel.create!({ name: "a", email: "a@example.com" })
    SqlxWriteEntryModel.create!({ name: "b", email: "b@example.com" })
    changed = SqlxWriteEntryModel.update_all!(nil, { name: "bulk" })
    assert_equal 2, changed
    rows = Sqlx::Base.rows_by_sql("SELECT name FROM write_entries ORDER BY id")
    assert_equal 2, rows.length
    assert_equal "bulk", rows[0]["name"]
    assert_equal "bulk", rows[1]["name"]
  end

  # An empty conditions hash is the shape a broken condition builder
  # leaves behind — the whole table is the explicit nil, so an empty
  # hash raises instead of quietly widening the rewrite to every row.
  def test_update_all_empty_conditions_raises
    begin
      SqlxCaptureModel.update_all!({}, { tag: "x" })
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Sqlx::Base.update_all!"
  end

  # Empty attrs: there is nothing to rewrite — the same rule
  # as update!'s empty attrs.
  def test_update_all_empty_attrs_raises
    begin
      SqlxCaptureModel.update_all!({ id: 1 }, {})
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Sqlx::Base.update_all!"
  end

  # An unknown column raises from the driver — the attr key is
  # code, so a typo surfaces as the SQL error, never a quiet no-op.
  def test_update_all_unknown_column_raises
    begin
      SqlxCaptureModel.update_all!({ id: 1 }, { bogus: "x" })
    rescue RuntimeError
      return
    end
    raise "expected a driver error from Sqlx::Base.update_all!"
  end

  # Undeclared model: the declaration stub raises before any SQL.
  def test_update_all_base_raises
    begin
      Sqlx::Base.update_all!({ id: 1 }, { name: "x" })
    rescue NotImplementedError
      return
    end
    raise "expected NotImplementedError from Sqlx::Base.update_all!"
  end

  # upsert end to end on a table with no primary key: the first call
  # inserts, a re-upsert of the same series key rewrites only the
  # updatable columns, and the return is the row count each time.
  def test_upsert_all_writes_and_rewrites
    inserted = PlainSeries.upsert_all!([
      { ts: "2026-10-01 00:00:00", service: "web", metric: "cpu", kind: "gauge", value: 1.0 },
      { ts: "2026-10-02 00:00:00", service: "web", metric: "mem", kind: "gauge", value: 2.0 }
    ], unique_by: [ :ts, :service, :metric ])
    assert_equal 2, inserted
    rewritten = PlainSeries.upsert_all!([
      { ts: "2026-10-01 00:00:00", service: "web", metric: "cpu", kind: "delta", value: 9.5 }
    ], unique_by: [ :ts, :service, :metric ])
    assert_equal 1, rewritten
    rows = Sqlx::Base.rows_by_sql("SELECT ts, kind, value FROM plain_series ORDER BY ts")
    assert_equal 2, rows.length
    assert_equal "delta", rows[0]["kind"]
    assert_equal 9.5, rows[0]["value"]
    assert_equal "2026-10-02 00:00:00", rows[1]["ts"]
    assert_equal "gauge", rows[1]["kind"]
  end

  # A conflict on ANOTHER unique index is not this statement's
  # business — targeting the series key leaves the second index to
  # raise, so a wrong-row update can never hide behind the
  # upsert.
  def test_upsert_all_other_unique_index_raises
    PlainSeries.upsert_all!([ { ts: "2026-10-01 00:00:00", service: "web", metric: "cpu", kind: "gauge", value: 1.0 } ],
                            unique_by: [ :ts, :service, :metric ])
    begin
      PlainSeries.upsert_all!([ { ts: "2026-10-02 00:00:00", service: "web", metric: "cpu", kind: "gauge", value: 2.0 } ],
                              unique_by: [ :ts, :service, :metric ])
    rescue Sqlx::RecordNotUnique
      return
    end
    raise "expected Sqlx::RecordNotUnique from Sqlx::Base.upsert_all!"
  end

  # Empty rows: there is no statement to build — raises like the empty
  # inputs of the write family.
  def test_upsert_all_empty_rows_raises
    begin
      PlainSeries.upsert_all!([], unique_by: [ :ts ])
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Sqlx::Base.upsert_all!"
  end

  # An empty unique_by has no conflict target: "any unique index"
  # is the silent policy this entry refuses to invent, and a plain
  # insert is create!'s job.
  def test_upsert_all_empty_unique_by_raises
    begin
      PlainSeries.upsert_all!([ { ts: "a", service: "web", metric: "cpu" } ], unique_by: [])
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Sqlx::Base.upsert_all!"
  end

  # Differing row keys: one statement has one column list — raises
  # instead of a row quietly losing values to a missing key.
  def test_upsert_all_unequal_keys_raises
    begin
      PlainSeries.upsert_all!([
        { ts: "a", service: "web", metric: "cpu" },
        { ts: "b", service: "web" }
      ], unique_by: [ :ts ])
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Sqlx::Base.upsert_all!"
  end

  # A conflict target outside the insert list would never fire — the
  # columns must be row keys, raises at the entry.
  def test_upsert_all_unique_by_outside_keys_raises
    begin
      PlainSeries.upsert_all!([ { ts: "a", service: "web" } ], unique_by: [ :ts, :metric ])
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Sqlx::Base.upsert_all!"
  end

  # Nothing left to update: every row key is part of the conflict
  # target — a skip-duplicates statement is not this entry.
  def test_upsert_all_no_updatable_raises
    begin
      PlainSeries.upsert_all!([ { ts: "a" } ], unique_by: [ :ts ])
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Sqlx::Base.upsert_all!"
  end

  # Undeclared model: the declaration stub raises before any SQL.
  def test_upsert_all_base_raises
    begin
      Sqlx::Base.upsert_all!([ { ts: "a" } ], unique_by: [ :ts ])
    rescue NotImplementedError
      return
    end
    raise "expected NotImplementedError from Sqlx::Base.upsert_all!"
  end

  # delete! end to end: the row is gone and the return is the
  # deleted-row count.
  def test_delete_removes_row_and_returns_count
    rec = SqlxWriteEntryModel.create!({ name: "doomed", email: "d@example.com" })
    deleted = SqlxWriteEntryModel.delete!(rec.id)
    assert_equal 1, deleted
    assert_equal false, SqlxWriteEntryModel.exists?(rec.id)
  end

  # An unknown id is silent: the count is 0 and no exception
  # rises — the caller's lookup already decided the 404 path.
  def test_delete_unknown_id_is_silent_zero
    deleted = SqlxWriteEntryModel.delete!(999)
    assert_equal 0, deleted
  end

  # Undeclared model: the declaration stub raises before any SQL.
  def test_delete_base_raises
    begin
      Sqlx::Base.delete!(1)
    rescue NotImplementedError
      return
    end
    raise "expected NotImplementedError from Sqlx::Base.delete!"
  end

  # An Array id raises: it would bind as text and delete nothing
  # on one adapter while the driver errors on the other — the shapes
  # delete_all! owns instead.
  def test_delete_array_id_raises
    begin
      SqlxWriteEntryModel.delete!([1, 2, 3])
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Sqlx::Base.delete!"
  end

  # A nil id raises: `id = NULL` matches no row on every adapter, so
  # the silent-0 answer would hide a caller bug.
  def test_delete_nil_id_raises
    begin
      SqlxWriteEntryModel.delete!(nil)
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Sqlx::Base.delete!"
  end

  # delete_all! end to end: every matching row goes and the return
  # is the deleted-row count.
  def test_delete_all_removes_matches_and_returns_count
    SqlxWriteEntryModel.create!({ name: "a", email: "a1@example.com" })
    SqlxWriteEntryModel.create!({ name: "a", email: "a2@example.com" })
    SqlxWriteEntryModel.create!({ name: "b", email: "b@example.com" })
    deleted = SqlxWriteEntryModel.delete_all!({ name: "a" })
    assert_equal 2, deleted
    assert_equal 1, SqlxWriteEntryModel.count
  end

  # The conditions rule rides where_clause: nil is IS NULL,
  # an Array is IN membership.
  def test_delete_all_array_condition
    SqlxWriteEntryModel.create!({ name: "x", email: "x1@example.com" })
    SqlxWriteEntryModel.create!({ name: "x", email: "x2@example.com" })
    SqlxWriteEntryModel.create!({ name: "y", email: "y@example.com" })
    deleted = SqlxWriteEntryModel.delete_all!({ name: ["x", "y"] })
    assert_equal 3, deleted
    assert_equal 0, SqlxWriteEntryModel.count
  end

  # nil conditions mean the whole table: every row goes and the
  # return is the deleted count — "every row" is the explicit nil,
  # never an empty hash.
  def test_delete_all_nil_conditions_whole_table
    SqlxWriteEntryModel.create!({ name: "a", email: "a@example.com" })
    SqlxWriteEntryModel.create!({ name: "b", email: "b@example.com" })
    deleted = SqlxWriteEntryModel.delete_all!(nil)
    assert_equal 2, deleted
    assert_equal 0, SqlxWriteEntryModel.count
  end

  # An empty conditions hash is the shape a broken condition builder
  # leaves behind — the whole table is the explicit nil, so an empty
  # hash raises instead of quietly erasing every row.
  def test_delete_all_empty_raises
    begin
      SqlxWriteEntryModel.delete_all!({})
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Sqlx::Base.delete_all!"
  end

  # Undeclared model: the declaration stub raises before any SQL.
  def test_delete_all_base_raises
    begin
      Sqlx::Base.delete_all!({ name: "x" })
    rescue NotImplementedError
      return
    end
    raise "expected NotImplementedError from Sqlx::Base.delete_all!"
  end

  # update! encodes the same way create! does — the attr's logical
  # value becomes stored text and the re-read record carries it back.
  def test_update_encodes_json_column
    rec = SqlxJsonModel.create!({ name: "j7", detail: { "v" => 1 } })
    updated = SqlxJsonModel.update!(rec.id, { detail: { "v" => 2 } })
    rows = Sqlx::Base.rows_by_sql("SELECT detail FROM json_samples WHERE id = ?", [ rec.id ])
    assert_equal '{"v":2}', rows[0]["detail"]
    assert_equal({ "v" => 2 }, updated.detail)
  end

  # update_all! encodes the SET side — the same declared column, the
  # same codec, through the batch entry.
  def test_update_all_encodes_json_column
    SqlxJsonModel.create!({ name: "b1", detail: { "v" => 1 } })
    SqlxJsonModel.create!({ name: "b2", detail: { "v" => 1 } })
    changed = SqlxJsonModel.update_all!({ name: [ "b1", "b2" ] }, { detail: { "batch" => true } })
    assert_equal 2, changed
    rows = Sqlx::Base.rows_by_sql("SELECT detail FROM json_samples ORDER BY name")
    assert_equal '{"batch":true}', rows[0]["detail"]
    assert_equal '{"batch":true}', rows[1]["detail"]
  end

  # upsert_all! encodes every row's declared column — the bulk entry
  # takes the same logical values as create!.
  def test_upsert_all_encodes_json_column
    changed = SqlxJsonModel.upsert_all!([
      { name: "u1", detail: { "a" => 1 } },
      { name: "u2", detail: { "a" => 2 } }
    ], unique_by: [ :name ])
    assert_equal 2, changed
    rows = Sqlx::Base.rows_by_sql("SELECT detail FROM json_samples ORDER BY name")
    assert_equal '{"a":1}', rows[0]["detail"]
    assert_equal '{"a":2}', rows[1]["detail"]
  end
end

FixtureRunner.run(SqlxModelWriteTest, [
  "test_delete_rejects_a_non_decimal_string",
  "test_update_rejects_a_non_decimal_string",
  "test_create_returns_persisted_record",
  "test_create_accepts_string_keys",
  "test_create_with_explicit_id_returns_that_row",
  "test_create_caller_timestamp_wins",
  "test_create_empty_attrs_raises",
  "test_create_unique_violation_raises_not_unique",
  "test_create_base_raises",
  "test_update_returns_persisted_record",
  "test_update_accepts_string_keys",
  "test_update_refreshes_updated_at",
  "test_update_caller_timestamp_wins",
  "test_update_unknown_id_raises",
  "test_update_empty_attrs_raises",
  "test_update_base_raises",
  "test_update_all_returns_affected_count",
  "test_update_all_accepts_string_keys",
  "test_update_all_range_conditions",
  "test_update_all_binds_caller_time",
  "test_update_all_does_not_update_updated_at",
  "test_update_all_nil_conditions_whole_table",
  "test_update_all_empty_conditions_raises",
  "test_update_all_empty_attrs_raises",
  "test_update_all_unknown_column_raises",
  "test_update_all_base_raises",
  "test_upsert_all_writes_and_rewrites",
  "test_upsert_all_other_unique_index_raises",
  "test_upsert_all_empty_rows_raises",
  "test_upsert_all_empty_unique_by_raises",
  "test_upsert_all_unequal_keys_raises",
  "test_upsert_all_unique_by_outside_keys_raises",
  "test_upsert_all_no_updatable_raises",
  "test_upsert_all_base_raises",
  "test_delete_removes_row_and_returns_count",
  "test_delete_unknown_id_is_silent_zero",
  "test_delete_base_raises",
  "test_delete_array_id_raises",
  "test_delete_nil_id_raises",
  "test_delete_all_removes_matches_and_returns_count",
  "test_delete_all_array_condition",
  "test_delete_all_nil_conditions_whole_table",
  "test_delete_all_empty_raises",
  "test_delete_all_base_raises",
  "test_update_encodes_json_column",
  "test_update_all_encodes_json_column",
  "test_upsert_all_encodes_json_column"
])
