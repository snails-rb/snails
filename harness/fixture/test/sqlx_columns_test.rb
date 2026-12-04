require_relative "support/sqlx_test_base"

# Sqlx::Base column contracts — declared columns, timestamps, JSON, nulls, and text ids.
class SqlxColumnsTest < SqlxTestBase
  # The declaration pair raises on the base: find_by splices both
  # values straight into the SELECT, so an undeclared table or
  # column list must raise before any SQL exists.
  def test_declaration_stubs_base_raises
    begin
      Sqlx::Base.table_name
    rescue NotImplementedError
    else
      raise "expected NotImplementedError from Sqlx::Base.table_name"
    end
    begin
      Sqlx::Base.only_columns
    rescue NotImplementedError
      return
    end
    raise "expected NotImplementedError from Sqlx::Base.only_columns"
  end

  # A text primary key keeps exact-string lookup: the model does not declare
  # id in integer_columns, so "1-welcome" is a valid key, not a cast error.
  def test_text_id_is_not_cast
    assert_equal "slug", SqlxTextIdModel.find("1-welcome")
  end

  # The default record building: with no from_row on the model, the
  # inherited walk copies every projected column and converts the
  # built-in timestamps plus the declared exceptions — the stored-TEXT
  # datetime becomes a Time (created_at with no declaration at all)
  # and the stored 1/0 becomes a boolean, NULL staying nil.
  def test_default_record_building_converts_declared_columns
    alpha = SqlxDeclaredModel.find(1)
    assert_equal "alpha", alpha.name
    assert_equal true, alpha.created_at.is_a?(Time)
    assert_equal Time.utc(2026, 10, 5, 17, 32, 2, 443000), alpha.created_at
    assert_equal Time.utc(2026, 10, 6, 8, 0, 0), alpha.seen_at
    assert_equal true, alpha.flag

    beta = SqlxDeclaredModel.find(2)
    assert_equal nil, beta.created_at
    assert_equal nil, beta.seen_at
    assert_equal false, beta.flag

    gamma = SqlxDeclaredModel.find(3)
    assert_equal nil, gamma.created_at
    assert_equal nil, gamma.seen_at
    assert_equal nil, gamma.flag
  end

  # The timestamp pair is legal even where the table has no such column:
  # the default record building passes the absent timestamps by, so a model
  # over a table without timestamps builds records without a declaration error.
  def test_default_timestamps_skip_when_table_lacks_them
    rec = SqlxStamplessModel.find(1)
    assert_equal "alpha", rec.name
  end

  # A declared exception outside only_columns raises — only the
  # built-in timestamps are exempt — so a typo fails at the declaration
  # instead of staying raw silently.
  def test_default_record_building_unknown_declared_column_raises
    begin
      SqlxBadDeclaredModel.find(1)
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from the unknown declared column"
  end

  # The named-row shape end to end: record building keys off column
  # names, so a SELECT whose column order differs from only_columns
  # still lands every value on its own attribute — the positional
  # read this shape replaced could only stay correct by hand.
  def test_record_building_is_column_order_independent
    rows = SqlxLoopModel.find_by_sql("SELECT name, id FROM samples WHERE id = 2")
    row = rows[0]
    assert_equal 2, row.id
    assert_equal "beta", row.name
  end

  # NULL arrives as nil for every column type — the type-specific
  # `_opt` readers were a positional artifact and are gone.
  def test_null_column_reads_as_nil
    SqlxWriteEntryModel.create!({ name: "nullable" })
    row = SqlxWriteEntryModel.find_by({ name: "nullable" })
    assert_equal nil, row.email
  end

  # The json round trip through a write entry and back: the caller
  # hands a logical Hash, the stored column is JSON text, and both the
  # re-read record and a fresh find carry the Hash again — no codec
  # call appears in app code.
  def test_json_column_roundtrips_through_create
    rec = SqlxJsonModel.create!({ name: "j1", detail: { "n" => 7 } })
    rows = Sqlx::Base.rows_by_sql("SELECT detail FROM json_samples WHERE name = ?", [ "j1" ])
    assert_equal '{"n":7}', rows[0]["detail"]
    assert_equal({ "n" => 7 }, rec.detail)
    found = SqlxJsonModel.find(rec.id)
    assert_equal({ "n" => 7 }, found.detail)
  end

  # A bare scalar number is the codec's scalar case: a JSON column may
  # store '42' as a number, so record building recovers the serialized text
  # before decoding — the value comes back equal, not raised and not
  # reshaped.
  def test_json_column_scalar_number_roundtrips
    integer_rec = SqlxJsonModel.create!({ name: "j2", detail: 42 })
    float_rec = SqlxJsonModel.create!({ name: "j3", detail: 4.5 })
    assert_equal 42, integer_rec.detail
    assert_equal 4.5, float_rec.detail
  end

  # nil is the codec's nil both ways: a column the caller never
  # passed reads back as nil, never as a decoded null or a String.
  def test_json_column_nil_reads_nil
    rec = SqlxJsonModel.create!({ name: "j4" })
    assert_equal nil, rec.detail
  end

  # A value JSON cannot represent stops at the write entry — the
  # codec's contract, so a Time never reaches the column as text.
  def test_json_non_encodable_value_raises
    begin
      SqlxJsonModel.create!({ name: "j5", detail: Time.now })
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from the json write entry"
  end

  # A json declaration outside only_columns fails during record building — the
  # same raises rule as the other type exceptions, never raw text
  # returned under a declared name.
  def test_json_declaration_outside_only_columns_raises
    rec = SqlxJsonModel.create!({ name: "j6", detail: { "seed" => true } })
    begin
      SqlxBadJsonModel.find(rec.id)
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from the unknown declared json column"
  end

  # No declaration means raw storage: the column stores and reads
  # exactly what it holds — the default json list is no codec at all.
  def test_undeclared_json_column_stays_raw_text
    rec = SqlxRawJsonModel.create!({ name: "raw1", detail: '{"raw":true}' })
    found = SqlxRawJsonModel.find(rec.id)
    assert_equal '{"raw":true}', found.detail
  end
end

FixtureRunner.run(SqlxColumnsTest, [
  "test_declaration_stubs_base_raises",
  "test_text_id_is_not_cast",
  "test_default_record_building_converts_declared_columns",
  "test_default_timestamps_skip_when_table_lacks_them",
  "test_default_record_building_unknown_declared_column_raises",
  "test_record_building_is_column_order_independent",
  "test_null_column_reads_as_nil",
  "test_json_column_roundtrips_through_create",
  "test_json_column_scalar_number_roundtrips",
  "test_json_column_nil_reads_nil",
  "test_json_non_encodable_value_raises",
  "test_json_declaration_outside_only_columns_raises",
  "test_undeclared_json_column_stays_raw_text"
])
