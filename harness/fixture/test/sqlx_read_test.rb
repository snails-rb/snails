require_relative "support/sqlx_test_base"

# Sqlx::Base read contracts — find/fetch/all/where conditions, projections, row reads, counts, and existence checks.
class SqlxReadTest < SqlxTestBase
  # Raised failure: the base itself implements no from_row, so a bare
  # find_by_sql fails from the marker instead of returning junk rows.
  def test_base_from_row_raises
    begin
      Sqlx::Base.find_by_sql("SELECT name FROM samples")
    rescue NotImplementedError
      return
    end
    raise "expected NotImplementedError from Sqlx::Base.from_row"
  end

  # Mapping: the model's from_row runs once per row and its return
  # values collect into find_by_sql's result array, in order.
  def test_find_by_sql_maps_rows
    names = SqlxCaptureModel.find_by_sql("SELECT name FROM samples ORDER BY id")
    assert_equal ["alpha", "beta", "gamma"], names
    assert_equal 3, SqlxCaptureModel.calls
  end

  # The wrapper-free multi-row shape: a cross-class reader whose
  # sidecar .rbs declares Array[<Model>] compiles and hands back
  # mapped records — the specialized walk and the declaration agree,
  # so no per-model record-building wrapper exists for typing.
  def test_cross_class_typed_array
    rows = SqlxCrossReader.read_samples
    assert_equal 3, rows.length
    assert_equal ["alpha", "beta", "gamma"], rows.map(&:name)
  end

  # Empty result: no rows means from_row never runs and the caller
  # gets an empty array, not nil.
  def test_empty_result
    names = SqlxCaptureModel.find_by_sql("SELECT name FROM samples WHERE id > 100")
    assert_equal [], names
    assert_equal 0, SqlxCaptureModel.calls
  end

  # Existence is answered without building a record (the counter stays 0).
  def test_exists_builds_no_record
    assert_equal true, SqlxCaptureModel.exists?({ name: "alpha" })
    assert_equal 0, SqlxCaptureModel.calls
  end

  # The raw-read half: a statement no model can stand behind hands back
  # name→value Hash rows, and it runs off the BASE — no
  # table_name/only_columns/from_row declaration needed, which is what
  # the record-building trio demands.
  def test_rows_by_sql_returns_hash_rows
    rows = Sqlx::Base.rows_by_sql("SELECT name, id FROM samples ORDER BY id LIMIT 1")
    assert_equal 1, rows.length
    assert_equal "alpha", rows[0]["name"]
    assert_equal 1, rows[0]["id"]
  end

  # Aliased/computed columns stay dynamic — the Hash is the honest
  # shape, so an aggregate needs no model either.
  def test_rows_by_sql_aggregate
    row = Sqlx::Base.rows_by_sql("SELECT count(*) AS total FROM samples")[0]
    assert_equal 3, row["total"]
  end

  # Empty result: an array, not nil — the same "never nil" rule the
  # read trio follows.
  def test_rows_by_sql_empty_is_array
    assert_equal [], Sqlx::Base.rows_by_sql("SELECT name FROM samples WHERE id > 100")
  end

  # And it builds no record — the capture counter stays at zero.
  def test_rows_by_sql_builds_no_record
    SqlxCaptureModel.rows_by_sql("SELECT name FROM samples ORDER BY id")
    assert_equal 0, SqlxCaptureModel.calls
  end

  # Undeclared model: the base owns no table/projection
  # declarations, so a bare find_by raises from the declaration
  # stub instead of answering nil.
  def test_find_by_base_raises
    begin
      Sqlx::Base.find_by({ name: "alpha" })
    rescue NotImplementedError
      return
    end
    raise "expected NotImplementedError from Sqlx::Base.find_by"
  end

  # The bang counterpart of the undeclared model: the base raises
  # NotImplementedError, not RecordNotFound — without declarations
  # neither miss path is reachable.
  def test_find_by_bang_base_raises
    begin
      Sqlx::Base.find_by!({ name: "alpha" })
    rescue NotImplementedError
      return
    end
    raise "expected NotImplementedError from Sqlx::Base.find_by!"
  end

  # The projection is the one shared assembly: every declared column
  # qualified and quoted, ready to splice after SELECT — the same
  # spelling find_by and a model's raw walk both build.
  def test_projection_qualifies_and_quotes
    assert_equal '"samples"."name"', SqlxCaptureModel.projection
  end

  # The same assembly quotes a reserved-word column, so the list
  # parses even where the bare name would not (the `order` fixture
  # cannot even be a DDL column name unquoted).
  def test_projection_quotes_reserved_column
    assert_equal '"ordered_items"."order"', SqlxReservedModel.projection
  end

  # Undeclared model: the declaration stubs raise before any list
  # exists — never a nil spliced into the caller's SELECT.
  def test_projection_base_raises
    begin
      Sqlx::Base.projection
    rescue NotImplementedError
      return
    end
    raise "expected NotImplementedError from Sqlx::Base.projection"
  end

  # The empty hash reaches find_by the same way — the declaration
  # pair is present, so the clause guard is what must fire.
  def test_find_by_empty_raises
    begin
      SqlxCaptureModel.find_by({})
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Sqlx::Base.find_by"
  end

  # The core shape end to end: the inherited find_by assembled from
  # the model's table/column declarations and where_clause answers
  # the row, or nil on a miss.
  def test_find_by_via_where_clause
    assert_equal "beta", SqlxCaptureModel.find_by({ id: 2 })
    assert_equal nil, SqlxCaptureModel.find_by({ id: 999 })
  end

  # find_by inherits the null test: the single-row lookup answers the
  # row whose column has a value, symmetric with the nil condition.
  def test_find_by_is_not_null_condition
    assert_equal "alpha", SqlxDeclaredModel.find_by({ seen_at: { is_not: nil } }).name
    assert_equal "beta", SqlxDeclaredModel.find_by({ seen_at: nil }).name
  end

  # A Time condition binds in the runtime's stored form, so the lookup
  # matches the row the stored text names.
  def test_find_by_time_condition_binds_to_the_stored_form
    assert_equal "alpha", SqlxDeclaredModel.find_by({ seen_at: Time.utc(2026, 10, 6, 8, 0, 0) }).name
  end

  # A value carrying a quote reaches the driver as a bound value, not
  # spliced SQL text, and the lookup still finds the row.
  def test_find_by_binds_a_quoted_string
    Sqlx::Database.exec("INSERT INTO samples (name) VALUES ('it''s')")
    assert_equal "it's", SqlxCaptureModel.find_by({ name: "it's" })
  end

  # Core quotes every identifier it assembles: `order` is a
  # reserved word that fails the SQL parse when unquoted (it cannot
  # even be a DDL column name without quotes), so the row can only
  # arrive through the quoted projection and table.
  def test_find_by_quotes_reserved_column
    assert_equal "asc", SqlxReservedModel.find_by({ id: 1 })
    assert_equal nil, SqlxReservedModel.find_by({ id: 999 })
  end

  # The bang counterpart raises RecordNotFound on the same miss — the two
  # miss paths stay distinct (nil vs raise).
  def test_find_by_bang_miss_raises
    begin
      SqlxCaptureModel.find_by!({ id: 999 })
    rescue Sqlx::RecordNotFound
      return
    end
    raise "expected Sqlx::RecordNotFound from SqlxCaptureModel.find_by!"
  end

  # The declared count: each model's table row total, straight from
  # COUNT(*) — no record building and no cursor for the caller to walk.
  # The reserved-word model rides along so the quoting policy is
  # shared with find_by.
  def test_count_returns_row_count
    assert_equal 3, SqlxCaptureModel.count
    assert_equal 1, SqlxReservedModel.count
  end

  # Zero, not a miss: an emptied table still answers a number —
  # count has no exception path for "no rows".
  def test_count_empty_table_is_zero
    Sqlx::Database.exec("DELETE FROM samples")
    assert_equal 0, SqlxCaptureModel.count
  end

  # A conditions hash counts the matching rows — the same conditions
  # contract find_by and delete_all! take (nil → IS NULL, an Array →
  # IN, anything else → equality).
  def test_count_with_conditions
    assert_equal 1, SqlxCaptureModel.count({ name: "beta" })
    assert_equal 0, SqlxCaptureModel.count({ name: "nobody" })
    assert_equal 3, SqlxCaptureModel.count({ tag: nil })
    assert_equal 3, SqlxCaptureModel.count({})
  end

  # The gap this closes at the model layer: counting rows whose
  # column has a value needs no raw aggregate — the null test is the
  # has-value side of the nil condition, and count inherits it.
  def test_count_is_not_null_condition
    assert_equal 3, SqlxDeclaredModel.count
    assert_equal 2, SqlxDeclaredModel.count({ seen_at: nil })
    assert_equal 1, SqlxDeclaredModel.count({ seen_at: { is_not: nil } })
  end

  # A read binds its values the way a write does — the value is not
  # spliced into the statement's text — and a value that does not fit
  # a placeholder raises.
  def test_read_binds_its_values
    rows = Sqlx::Base.rows_by_sql("SELECT name FROM samples WHERE name = ?", [ "beta" ])
    assert_equal 1, rows.length
    assert_equal "beta", rows[0]["name"]
    begin
      Sqlx::Base.rows_by_sql("SELECT name FROM samples WHERE name = ? AND tag = ?", [ "beta" ])
    rescue ArgumentError => e
      raise "unexpected message: #{e.message}" unless e.message.include?("placeholders")
      return
    end
    raise "expected a value/placeholder mismatch to raise"
  end

  # A step-time driver error is not an empty result: abs() of the
  # smallest 64-bit integer prepares fine and fails while stepping, so
  # the read path must raise instead of answering [].
  def test_step_error_is_not_an_empty_result
    begin
      Sqlx::Base.rows_by_sql("SELECT abs(-9223372036854775807 - 1)")
    rescue
      return
    end
    raise "expected a failing step to raise, not answer an empty result"
  end

  # A statement with a `?` and no value list is a missing bind, not a
  # NULL: the read entry checks even when the list is absent.
  def test_read_without_values_raises
    begin
      Sqlx::Base.rows_by_sql("SELECT name FROM samples WHERE name = ?")
    rescue ArgumentError => e
      raise "unexpected message: #{e.message}" unless e.message.include?("placeholders")
      return
    end
    raise "expected a missing value list to raise"
  end

  # The record-building entry delegates to the raw one, so the same missing
  # value list is raises before a row is mapped.
  def test_find_by_sql_without_values_raises
    begin
      SqlxCaptureModel.find_by_sql("SELECT name FROM samples WHERE name = ?")
    rescue ArgumentError => e
      raise "unexpected message: #{e.message}" unless e.message.include?("placeholders")
      return
    end
    raise "expected a missing value list to raise through find_by_sql"
  end

  # The raw single-row counterpart takes the same value list as rows_by_sql.
  def test_row_by_sql_takes_values
    row = Sqlx::Base.row_by_sql("SELECT name, tag FROM samples WHERE name = ? ORDER BY id", [ "beta" ])
    assert_equal "beta", row["name"]
    assert_equal nil, Sqlx::Base.row_by_sql("SELECT name FROM samples WHERE name = ?", [ "nobody" ])
  end

  # The raw single-row form: the first row, keyed by column name, or
  # nil when the statement yields none. It is the raw counterpart of
  # the model-level single-row read — the same query without the
  # record building.
  def test_row_by_sql_returns_the_first_row
    row = Sqlx::Base.row_by_sql("SELECT name, tag FROM samples ORDER BY id")
    assert_equal "alpha", row["name"]
    assert_equal nil, Sqlx::Base.row_by_sql("SELECT name FROM samples WHERE name = 'nobody'")
  end

  # The missing declaration raises the same way find_by's is: the
  # base has no table to count, so the stub raises before any SQL.
  def test_count_base_raises
    begin
      Sqlx::Base.count
    rescue NotImplementedError
      return
    end
    raise "expected NotImplementedError from Sqlx::Base.count"
  end

  # The id lookup answers the record for a matching row.
  def test_find_returns_record
    assert_equal "beta", SqlxCaptureModel.find(2)
  end

  # A miss raises — never nil — so a gone row becomes a 404 at the
  # call site instead of a nil that fails downstream.
  def test_find_miss_raises
    begin
      SqlxCaptureModel.find(999)
    rescue Sqlx::RecordNotFound
      return
    end
    raise "expected Sqlx::RecordNotFound from SqlxCaptureModel.find"
  end

  # The base has no table to look up: the declaration stub raises
  # before any SQL.
  def test_find_base_raises
    begin
      Sqlx::Base.find(1)
    rescue NotImplementedError
      return
    end
    raise "expected NotImplementedError from Sqlx::Base.find"
  end

  # A decimal String id is cast through the model's integer declaration; the
  # condition reaches the DB as an Integer instead of text.
  def test_find_casts_a_decimal_string
    assert_equal "beta", SqlxCaptureModel.find("2")
  end

  # A non-decimal String id is a malformed condition value, not a miss: the
  # cast fails before the query instead of silently binding "1-welcome".
  def test_find_rejects_a_non_decimal_string
    begin
      SqlxCaptureModel.find("1-welcome")
    rescue Sqlx::CastError
      return
    end
    raise "expected Sqlx::CastError from SqlxCaptureModel.find"
  end

  # find_by and count ride the same condition path, so the declaration casts
  # without a second model method.
  def test_conditions_cast_integer_columns
    assert_equal "beta", SqlxCaptureModel.find_by({ id: "2" })
    assert_equal 1, SqlxCaptureModel.count({ id: "2" })
  end

  # An IN list casts each element; the whole condition fails if one element is
  # not a decimal integer.
  def test_conditions_cast_integer_array_elements
    names = SqlxCaptureModel.fetch_many({ id: ["1", "3"] }, order: :asc)
    assert_equal 2, names.length
    assert_equal "alpha", names[0]
    assert_equal "gamma", names[1]
  end

  # A column declared as another logical type keeps that type: the schema's
  # INTEGER backing is not enough to integer-cast a boolean condition.
  def test_conditions_skip_boolean_columns
    assert_equal 1, SqlxDeclaredModel.count({ flag: true })
  end

  # The conditions-hash form answers true for a matching row and
  # false for a miss — find_by's rule without record building.
  def test_exists_with_conditions
    assert_equal true, SqlxCaptureModel.exists?({ id: 2 })
    assert_equal false, SqlxCaptureModel.exists?({ id: 999 })
  end

  # The scalar form is the id shorthand — the shape the consumer
  # models' exists?(user_id) call sites already use.
  def test_exists_positional_id
    assert_equal true, SqlxCaptureModel.exists?(2)
    assert_equal false, SqlxCaptureModel.exists?(999)
  end

  # No argument (or an empty hash) asks whether the table has any
  # row at all: true with rows, false once they are gone.
  def test_exists_any_row
    assert_equal true, SqlxCaptureModel.exists?
    assert_equal true, SqlxCaptureModel.exists?({})
    Sqlx::Database.exec("DELETE FROM samples")
    assert_equal false, SqlxCaptureModel.exists?
    assert_equal false, SqlxCaptureModel.exists?({})
  end

  # nil answers false — there is no row named by nothing, and the
  # documented answer is no query at all for it.
  def test_exists_nil_is_false
    assert_equal false, SqlxCaptureModel.exists?(nil)
  end

  # The base has no table to probe: the declaration stub raises
  # before any SQL.
  def test_exists_base_raises
    begin
      Sqlx::Base.exists?
    rescue NotImplementedError
      return
    end
    raise "expected NotImplementedError from Sqlx::Base.exists?"
  end

  # Spec-only: the base declares all's signature and
  # semantics but owes no SQL — a bare call raises instead of
  # handing back an empty array that reads as "no rows".
  def test_all_base_raises
    begin
      Sqlx::Base.all
    rescue NotImplementedError
      return
    end
    raise "expected NotImplementedError from Sqlx::Base.all"
  end

  # The standard shape from the spec comment: the walk lives in
  # the model over its own projection, and every row arrives —
  # the recipe this spec pins does not rot.
  def test_all_via_recipe
    rows = SqlxCaptureModel.all
    assert_equal 3, rows.length
  end

  # The order option decides which matching row arrives: among two
  # rows sharing the condition, :desc hands back the higher id and
  # :asc the lower one.
  def test_find_by_order_desc_returns_last_match
    Sqlx::Database.exec("INSERT INTO samples (name, tag) VALUES ('beta', 'dup'), ('gamma', 'dup')")
    assert_equal "gamma", SqlxCaptureModel.find_by({ tag: "dup" }, order: :desc)
  end

  def test_find_by_order_asc_returns_first_match
    Sqlx::Database.exec("INSERT INTO samples (name, tag) VALUES ('beta', 'dup'), ('gamma', 'dup')")
    assert_equal "beta", SqlxCaptureModel.find_by({ tag: "dup" }, order: :asc)
  end

  # Order without conditions is a defined question: the table's
  # last row for :desc, its first row for :asc — while a bare
  # empty hash still raises (the find_by_empty case above).
  def test_find_by_empty_with_order_returns_table_edge
    assert_equal "gamma", SqlxCaptureModel.find_by({}, order: :desc)
    assert_equal "alpha", SqlxCaptureModel.find_by({}, order: :asc)
  end

  # A typo'd order fails raises before any SQL — it must never
  # silently fall back to an unordered row.
  def test_find_by_invalid_order_raises
    begin
      SqlxCaptureModel.find_by({ name: "alpha" }, order: :descending)
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Sqlx::Base.find_by"
  end

  # The end-to-end shape membership exists for: a
  # filtered read through find_by — a row inside the set arrives,
  # a set that misses answers nil like any equality miss.
  def test_find_by_array_condition
    assert_equal "alpha", SqlxCaptureModel.find_by({ name: ["alpha", "zeta"] })
    assert_equal nil, SqlxCaptureModel.find_by({ name: ["zeta", "yap"] })
  end

  # Membership rides the order option too: among the rows whose
  # name is in the set, :desc picks the highest id and :asc the
  # lowest — the filtered latest-read that used to need
  # hand-written SQL.
  def test_find_by_array_condition_with_order
    Sqlx::Database.exec("INSERT INTO samples (name, tag) VALUES ('beta', 'dup'), ('gamma', 'dup')")
    assert_equal "gamma",
                 SqlxCaptureModel.find_by({ name: ["beta", "gamma"], tag: "dup" }, order: :desc)
    assert_equal "beta",
                 SqlxCaptureModel.find_by({ name: ["beta", "gamma"], tag: "dup" }, order: :asc)
  end

  # The multi-row counterpart end to end: the inherited fetch_many
  # assembles from the model's declarations, and a single matching
  # row still collects into an array — the shape never collapses to
  # a bare record.
  def test_fetch_many_single_match_is_array
    assert_equal ["beta"], SqlxCaptureModel.fetch_many({ id: 2 })
  end

  # No match answers [], not nil — and from_row never runs (the
  # counter stays at the reset setup left it).
  def test_fetch_many_empty_result
    assert_equal [], SqlxCaptureModel.fetch_many({ id: 999 })
    assert_equal 0, SqlxCaptureModel.calls
  end

  # Membership rides along: an Array condition filters the rows the
  # same way find_by's does — where_clause's rule is shared.
  def test_fetch_many_array_condition
    Sqlx::Database.exec("INSERT INTO samples (name, tag) VALUES ('beta', 'dup'), ('gamma', 'dup')")
    assert_equal ["beta", "gamma"],
                 SqlxCaptureModel.fetch_many({ name: ["beta", "gamma"], tag: "dup" }, order: :asc)
  end

  # The multi-row reader inherits the null test: only rows that have
  # the value come back, built by the model's default.
  def test_fetch_many_is_not_null_condition
    rows = SqlxDeclaredModel.fetch_many({ seen_at: { is_not: nil } })
    assert_equal ["alpha"], rows.map(&:name)
  end

  # The order option sorts the returned rows by id: :desc is the
  # highest id first, :asc the lowest — the ordered association
  # reader that used to hand-write ORDER BY.
  def test_fetch_many_order_desc
    Sqlx::Database.exec("INSERT INTO samples (name, tag) VALUES ('beta', 'dup'), ('gamma', 'dup')")
    assert_equal ["gamma", "beta"], SqlxCaptureModel.fetch_many({ tag: "dup" }, order: :desc)
  end

  def test_fetch_many_order_asc
    Sqlx::Database.exec("INSERT INTO samples (name, tag) VALUES ('beta', 'dup'), ('gamma', 'dup')")
    assert_equal ["beta", "gamma"], SqlxCaptureModel.fetch_many({ tag: "dup" }, order: :asc)
  end

  # A typo'd order fails raises before any SQL — never silently
  # unordered rows (the find_by rule, multi-row edition).
  def test_fetch_many_invalid_order_raises
    begin
      SqlxCaptureModel.fetch_many({ tag: "dup" }, order: :descending)
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Sqlx::Base.fetch_many"
  end

  # An empty conditions hash is the shape a broken condition builder
  # leaves behind — the whole table is the explicit nil, so an empty
  # hash raises instead of quietly widening the read to every row.
  def test_fetch_many_empty_raises
    begin
      SqlxCaptureModel.fetch_many({})
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Sqlx::Base.fetch_many"
  end

  # nil conditions mean the whole table: every row comes back,
  # built through the receiver's from_row — "every row" is the
  # explicit nil, never an empty hash.
  def test_fetch_many_nil_conditions_whole_table
    assert_equal ["alpha", "beta", "gamma"], SqlxCaptureModel.fetch_many(nil)
  end

  # The order option rides the whole-table read the same way it rides
  # a conditional one: nil is every row, sorted by id.
  def test_fetch_many_nil_conditions_order
    assert_equal ["gamma", "beta", "alpha"], SqlxCaptureModel.fetch_many(nil, order: :desc)
    assert_equal ["alpha", "beta", "gamma"], SqlxCaptureModel.fetch_many(nil, order: :asc)
  end

  # The declaration pair raises the same way find_by's is: the
  # base has no table or column list to assemble from.
  def test_fetch_many_base_raises
    begin
      Sqlx::Base.fetch_many({ name: "alpha" })
    rescue NotImplementedError
      return
    end
    raise "expected NotImplementedError from Sqlx::Base.fetch_many"
  end

  # The typed multi-row shape through the core method: a cross-class
  # reader whose sidecar declares Array[<Model>] compiles over
  # fetch_many — the delegated walk still specializes on the
  # concrete receiver, so association readers stay wrapper-free.
  def test_fetch_many_cross_class_typed_array
    rows = SqlxCrossReader.read_by_name("alpha")
    assert_equal 1, rows.length
    assert_equal "alpha", rows[0].name
  end

  # A bounded read stops at the SQL window instead of collecting every
  # match: limit keeps the first N rows of the requested order.
  def test_fetch_many_limit_returns_the_first_n
    assert_equal ["alpha", "beta"], SqlxCaptureModel.fetch_many(nil, order: :asc, limit: 2)
  end

  # Limit without order is still a bounded read — which rows arrive is
  # implementation-defined, so the contract pins only the count.
  def test_fetch_many_limit_without_order_bounds_the_read
    assert_equal 2, SqlxCaptureModel.fetch_many(nil, limit: 2).length
  end

  # Offset walks one row at a time: the pages cover the table exactly
  # once, and the page past the end answers an empty array.
  def test_fetch_many_limit_offset_pages_without_repeats
    first = SqlxCaptureModel.fetch_many(nil, order: :asc, limit: 1, offset: 0)
    second = SqlxCaptureModel.fetch_many(nil, order: :asc, limit: 1, offset: 1)
    third = SqlxCaptureModel.fetch_many(nil, order: :asc, limit: 1, offset: 2)
    past = SqlxCaptureModel.fetch_many(nil, order: :asc, limit: 1, offset: 3)
    assert_equal ["alpha"], first
    assert_equal ["beta"], second
    assert_equal ["gamma"], third
    assert_equal [], past
  end

  # The conditions contract rides the window unchanged.
  def test_fetch_many_limit_with_conditions
    Sqlx::Database.exec("INSERT INTO samples (name, tag) VALUES ('beta', 'dup'), ('gamma', 'dup')")
    assert_equal ["gamma"], SqlxCaptureModel.fetch_many({ tag: "dup" }, order: :desc, limit: 1)
  end

  # A limit larger than the match set returns every match, and an
  # offset past the set returns none — both are window edges, not
  # errors.
  def test_fetch_many_limit_beyond_rows_returns_all
    assert_equal ["alpha", "beta", "gamma"], SqlxCaptureModel.fetch_many(nil, order: :asc, limit: 10)
    assert_equal [], SqlxCaptureModel.fetch_many(nil, order: :asc, limit: 2, offset: 10)
  end

  # A zero limit is a broken page size, not an empty page: it raises
  # before any SQL runs.
  def test_fetch_many_limit_zero_raises
    raised = false
    begin
      SqlxCaptureModel.fetch_many(nil, limit: 0)
    rescue ArgumentError
      raised = true
    end
    assert_equal true, raised
  end

  # A negative limit is rejected at the entry point.
  def test_fetch_many_negative_limit_raises
    raised = false
    begin
      SqlxCaptureModel.fetch_many(nil, limit: -1)
    rescue ArgumentError
      raised = true
    end
    assert_equal true, raised
  end

  # An offset without a limit would read the whole tail, so the entry
  # point rejects it before SQL runs.
  def test_fetch_many_offset_without_limit_raises
    raised = false
    begin
      SqlxCaptureModel.fetch_many(nil, order: :asc, offset: 1)
    rescue ArgumentError
      raised = true
    end
    assert_equal true, raised
  end

  # A page without a sort can repeat or skip rows under writes, so an
  # offset requires order.
  def test_fetch_many_offset_without_order_raises
    raised = false
    begin
      SqlxCaptureModel.fetch_many(nil, limit: 1, offset: 1)
    rescue ArgumentError
      raised = true
    end
    assert_equal true, raised
  end

  # A negative offset is rejected at the entry point.
  def test_fetch_many_negative_offset_raises
    raised = false
    begin
      SqlxCaptureModel.fetch_many(nil, order: :asc, limit: 1, offset: -1)
    rescue ArgumentError
      raised = true
    end
    assert_equal true, raised
  end
end

FixtureRunner.run(SqlxReadTest, [
  "test_base_from_row_raises",
  "test_find_by_sql_maps_rows",
  "test_cross_class_typed_array",
  "test_empty_result",
  "test_exists_builds_no_record",
  "test_rows_by_sql_returns_hash_rows",
  "test_rows_by_sql_aggregate",
  "test_rows_by_sql_empty_is_array",
  "test_rows_by_sql_builds_no_record",
  "test_find_by_base_raises",
  "test_find_by_bang_base_raises",
  "test_projection_qualifies_and_quotes",
  "test_projection_quotes_reserved_column",
  "test_projection_base_raises",
  "test_find_by_empty_raises",
  "test_find_by_via_where_clause",
  "test_find_by_is_not_null_condition",
  "test_find_by_time_condition_binds_to_the_stored_form",
  "test_find_by_binds_a_quoted_string",
  "test_find_by_quotes_reserved_column",
  "test_find_by_bang_miss_raises",
  "test_count_returns_row_count",
  "test_count_empty_table_is_zero",
  "test_count_with_conditions",
  "test_count_is_not_null_condition",
  "test_read_binds_its_values",
  "test_step_error_is_not_an_empty_result",
  "test_read_without_values_raises",
  "test_find_by_sql_without_values_raises",
  "test_row_by_sql_takes_values",
  "test_row_by_sql_returns_the_first_row",
  "test_count_base_raises",
  "test_find_returns_record",
  "test_find_miss_raises",
  "test_find_base_raises",
  "test_find_casts_a_decimal_string",
  "test_find_rejects_a_non_decimal_string",
  "test_conditions_cast_integer_columns",
  "test_conditions_cast_integer_array_elements",
  "test_conditions_skip_boolean_columns",
  "test_exists_with_conditions",
  "test_exists_positional_id",
  "test_exists_any_row",
  "test_exists_nil_is_false",
  "test_exists_base_raises",
  "test_all_base_raises",
  "test_all_via_recipe",
  "test_find_by_order_desc_returns_last_match",
  "test_find_by_order_asc_returns_first_match",
  "test_find_by_empty_with_order_returns_table_edge",
  "test_find_by_invalid_order_raises",
  "test_find_by_array_condition",
  "test_find_by_array_condition_with_order",
  "test_fetch_many_single_match_is_array",
  "test_fetch_many_empty_result",
  "test_fetch_many_array_condition",
  "test_fetch_many_is_not_null_condition",
  "test_fetch_many_order_desc",
  "test_fetch_many_order_asc",
  "test_fetch_many_invalid_order_raises",
  "test_fetch_many_empty_raises",
  "test_fetch_many_nil_conditions_whole_table",
  "test_fetch_many_nil_conditions_order",
  "test_fetch_many_base_raises",
  "test_fetch_many_cross_class_typed_array",
  "test_fetch_many_limit_returns_the_first_n",
  "test_fetch_many_limit_without_order_bounds_the_read",
  "test_fetch_many_limit_offset_pages_without_repeats",
  "test_fetch_many_limit_with_conditions",
  "test_fetch_many_limit_beyond_rows_returns_all",
  "test_fetch_many_limit_zero_raises",
  "test_fetch_many_negative_limit_raises",
  "test_fetch_many_offset_without_limit_raises",
  "test_fetch_many_offset_without_order_raises",
  "test_fetch_many_negative_offset_raises"
])
