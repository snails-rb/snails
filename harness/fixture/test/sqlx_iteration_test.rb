require_relative "support/sqlx_test_base"

# Sqlx::Base iteration contracts — find_each, find_in_batches, and loop cursor semantics.
class SqlxIterationTest < SqlxTestBase
  # The walk visits every row once, in id order, through batches: two
  # rows then the remainder — no boundary repeat.
  def test_find_each_nil_conditions_walks_the_whole_table
    seen = []
    SqlxEachModel.find_each(nil, batch_size: 2) { |name| seen << name }
    assert_equal ["alpha", "beta", "gamma"], seen
    assert_equal 3, SqlxEachModel.calls
  end

  # The default batch size is a page, not a total cap: the whole
  # three-row table arrives and is still visited once.
  def test_find_each_default_batch_size_walks_the_whole_table
    seen = []
    SqlxEachModel.find_each(nil) { |name| seen << name }
    assert_equal ["alpha", "beta", "gamma"], seen
  end

  # The record path rides the same walk: a model's readers answer on
  # each yielded record, not on a raw row Hash.
  def test_find_each_yields_model_records
    names = []
    SqlxLoopModel.find_each(nil, batch_size: 2) { |row| names << row.name }
    assert_equal ["alpha", "beta", "gamma"], names
  end

  # One-row batches put every row on a boundary — still exactly once.
  def test_find_each_batch_size_one_hits_every_boundary
    seen = []
    SqlxEachModel.find_each(nil, batch_size: 1) { |name| seen << name }
    assert_equal ["alpha", "beta", "gamma"], seen
  end

  # A full final batch costs one empty follow-up query; the walk still
  # yields each row once.
  def test_find_each_exact_batch_size_does_not_repeat
    seen = []
    SqlxEachModel.find_each(nil, batch_size: 3) { |name| seen << name }
    assert_equal ["alpha", "beta", "gamma"], seen
  end

  # The conditions contract filters the walk and the cursor still
  # advances across the matching rows only.
  def test_find_each_conditions_filter_rows
    Sqlx::Database.exec("INSERT INTO samples (name, tag) VALUES ('beta', 'dup'), ('gamma', 'dup')")
    seen = []
    SqlxEachModel.find_each({ tag: "dup" }, batch_size: 1) { |name| seen << name }
    assert_equal ["beta", "gamma"], seen
  end

  # An id condition and the cursor combine with AND: the walk stays
  # inside the condition and never repeats the cursor row.
  def test_find_each_id_condition_combines_with_the_cursor
    seen = []
    SqlxEachModel.find_each({ id: [2, 3] }, batch_size: 1) { |name| seen << name }
    assert_equal ["beta", "gamma"], seen
  end

  # The cursor is keyset, not an offset: inserting a row before the
  # cursor between batches does not repeat an already-seen row (an
  # offset page would shift and yield alpha twice).
  def test_find_each_cursor_is_keyset_not_offset
    seen = []
    inserted = false
    SqlxEachModel.find_each(nil, batch_size: 1) do |name|
      seen << name
      unless inserted
        Sqlx::Database.exec("INSERT INTO samples (id, name) VALUES (0, 'zero')")
        inserted = true
      end
    end
    assert_equal ["alpha", "beta", "gamma"], seen
    assert_equal 3, SqlxEachModel.calls
  end

  # No matching row means no yield and no record building.
  def test_find_each_empty_result_yields_nothing
    seen = []
    SqlxEachModel.find_each({ name: "zeta" }, batch_size: 2) { |name| seen << name }
    assert_equal [], seen
    assert_equal 0, SqlxEachModel.calls
  end

  # The whole table is spelled nil; an empty hash is the broken-builder
  # shape and raises before any SQL runs.
  def test_find_each_empty_conditions_raises
    raised = false
    begin
      SqlxEachModel.find_each({}) { |name| name }
    rescue ArgumentError
      raised = true
    end
    assert_equal true, raised
  end

  # A page size must be positive: zero and negative are rejected at the
  # entry point. A non-Integer is already a build-time type error, so
  # the harness covers the runtime half.
  def test_find_each_non_positive_batch_size_raises
    zero = false
    begin
      SqlxEachModel.find_each(nil, batch_size: 0) { |name| name }
    rescue ArgumentError
      zero = true
    end
    negative = false
    begin
      SqlxEachModel.find_each(nil, batch_size: -1) { |name| name }
    rescue ArgumentError
      negative = true
    end
    assert_equal true, zero
    assert_equal true, negative
  end

  # Without a block there is no work to do; returning an enumerator
  # would hide the missing callback, so the entry point raises.
  def test_find_each_requires_a_block
    raised = false
    begin
      SqlxEachModel.find_each(nil)
    rescue ArgumentError
      raised = true
    end
    assert_equal true, raised
  end

  # The cursor is read from the projection: a model that omits id
  # cannot walk (a silent stop after the first batch is the failure
  # thraises check prevents).
  def test_find_each_requires_id_projection
    raised = false
    begin
      SqlxCaptureModel.find_each(nil) { |name| name }
    rescue ArgumentError
      raised = true
    end
    assert_equal true, raised
  end

  # The base has no declarations, so the walk fails through the same
  # declaration stubs as the other read entries.
  def test_find_each_base_raises
    begin
      Sqlx::Base.find_each(nil) { |row| row }
    rescue NotImplementedError
      return
    end
    raise "expected NotImplementedError from Sqlx::Base.find_each"
  end

  # break in the block stops the walk at that row; the remaining rows
  # are never built.
  def test_find_each_break_stops_the_walk
    seen = []
    SqlxEachModel.find_each(nil, batch_size: 1) do |name|
      seen << name
      break if name == "beta"
    end
    assert_equal ["alpha", "beta"], seen
    assert_equal 2, SqlxEachModel.calls
  end

  # Batching is real, not a full load followed by yields: at the first
  # yield only the first one-row batch has been built.
  def test_find_each_builds_one_batch_at_a_time
    seen = []
    SqlxEachModel.find_each(nil, batch_size: 1) do |name|
      seen << name
      if seen.length == 1
        assert_equal 1, SqlxEachModel.calls
      end
    end
    assert_equal ["alpha", "beta", "gamma"], seen
    assert_equal 3, SqlxEachModel.calls
  end

  # The bulk walk yields whole batches: two rows then the final short
  # batch, so one block call can carry one bulk operation.
  def test_find_in_batches_yields_batch_arrays
    batches = []
    SqlxEachModel.find_in_batches(nil, batch_size: 2) { |rows| batches << rows }
    assert_equal 2, batches.length
    assert_equal ["alpha", "beta"], batches[0]
    assert_equal ["gamma"], batches[1]
  end

  # The default page size is a page, not a cap: the three-row table is
  # one batch.
  def test_find_in_batches_default_batch_size_is_one_batch
    batches = []
    SqlxEachModel.find_in_batches(nil) { |rows| batches << rows }
    assert_equal 1, batches.length
    assert_equal 3, batches[0].length
  end

  # A full final batch does not repeat: three rows in batches of three
  # arrive as one batch, then the empty follow-up stops the walk.
  def test_find_in_batches_exact_batch_size_does_not_repeat
    batches = []
    SqlxEachModel.find_in_batches(nil, batch_size: 3) { |rows| batches << rows }
    assert_equal 1, batches.length
    assert_equal ["alpha", "beta", "gamma"], batches[0]
  end

  # The conditions contract filters the batches, and the cursor still
  # advances across the matching rows only.
  def test_find_in_batches_conditions_filter_rows
    Sqlx::Database.exec("INSERT INTO samples (name, tag) VALUES ('beta', 'dup'), ('gamma', 'dup')")
    batches = []
    SqlxEachModel.find_in_batches({ tag: "dup" }, batch_size: 1) { |rows| batches << rows }
    assert_equal [["beta"], ["gamma"]], batches
  end

  # The model-record path works through the bulk walk the same way.
  def test_find_in_batches_yields_model_records
    batches = []
    SqlxLoopModel.find_in_batches(nil, batch_size: 2) { |rows| batches << rows }
    assert_equal 2, batches.length
    assert_equal ["alpha", "beta"], batches[0].map { |row| row.name }
    assert_equal ["gamma"], batches[1].map { |row| row.name }
  end

  # The cursor is keyset, not an offset: inserting a row before the
  # cursor between batches does not repeat an already-seen row.
  def test_find_in_batches_cursor_is_keyset_not_offset
    batches = []
    inserted = false
    SqlxEachModel.find_in_batches(nil, batch_size: 1) do |rows|
      batches << rows
      unless inserted
        Sqlx::Database.exec("INSERT INTO samples (id, name) VALUES (0, 'zero')")
        inserted = true
      end
    end
    assert_equal [["alpha"], ["beta"], ["gamma"]], batches
  end

  # One bulk operation per batch: the batch array's ids feed
  # update_all!, so the writes are one statement per batch, not one per
  # record.
  def test_find_in_batches_bulk_update_per_batch
    SqlxLoopModel.find_in_batches(nil, batch_size: 2) do |records|
      ids = records.map { |record| record.id }
      SqlxLoopModel.update_all!({ id: ids }, { tag: "seen" })
    end
    assert_equal ["alpha", "beta", "gamma"], SqlxCaptureModel.fetch_many({ tag: "seen" }, order: :asc)
  end

  # No matching row means no batch and no record building.
  def test_find_in_batches_empty_result_yields_nothing
    batches = []
    SqlxEachModel.find_in_batches({ name: "zeta" }, batch_size: 2) { |rows| batches << rows }
    assert_equal [], batches
    assert_equal 0, SqlxEachModel.calls
  end

  # The whole table is spelled nil; an empty hash raises before SQL.
  def test_find_in_batches_empty_conditions_raises
    raised = false
    begin
      SqlxEachModel.find_in_batches({}) { |rows| rows }
    rescue ArgumentError
      raised = true
    end
    assert_equal true, raised
  end

  # A page size must be positive: zero and negative are rejected.
  def test_find_in_batches_non_positive_batch_size_raises
    zero = false
    begin
      SqlxEachModel.find_in_batches(nil, batch_size: 0) { |rows| rows }
    rescue ArgumentError
      zero = true
    end
    negative = false
    begin
      SqlxEachModel.find_in_batches(nil, batch_size: -1) { |rows| rows }
    rescue ArgumentError
      negative = true
    end
    assert_equal true, zero
    assert_equal true, negative
  end

  # Without a block there is no work to do; the entry point raises.
  def test_find_in_batches_requires_a_block
    raised = false
    begin
      SqlxEachModel.find_in_batches(nil)
    rescue ArgumentError
      raised = true
    end
    assert_equal true, raised
  end

  # The cursor is read from the projection: a model without id cannot
  # use the bulk walk.
  def test_find_in_batches_requires_id_projection
    raised = false
    begin
      SqlxCaptureModel.find_in_batches(nil) { |rows| rows }
    rescue ArgumentError
      raised = true
    end
    assert_equal true, raised
  end

  # The base has no declarations, so the bulk walk fails through the
  # same declaration stubs.
  def test_find_in_batches_base_raises
    begin
      Sqlx::Base.find_in_batches(nil) { |rows| rows }
    rescue NotImplementedError
      return
    end
    raise "expected NotImplementedError from Sqlx::Base.find_in_batches"
  end

  # break in the block stops the walk before the next batch query.
  def test_find_in_batches_break_stops_the_walk
    batches = []
    SqlxEachModel.find_in_batches(nil, batch_size: 1) do |rows|
      batches << rows
      break
    end
    assert_equal [["alpha"]], batches
    assert_equal 1, SqlxEachModel.calls
  end

  # The whole batch is built before the block runs, but the next
  # batch is not: at the first yield only two of the three rows have
  # been built.
  def test_find_in_batches_builds_one_batch_at_a_time
    batches = []
    SqlxEachModel.find_in_batches(nil, batch_size: 2) do |rows|
      batches << rows
      if batches.length == 1
        assert_equal 2, SqlxEachModel.calls
      end
    end
    assert_equal 2, batches.length
    assert_equal 3, SqlxEachModel.calls
  end

  # The hash-backed path end to end: the inherited find_by assembles
  # from the model's declarations and builds through from_row into
  # the generic initialize — the loop-generated readers answer with
  # no hand-written initialize or attr_reader anywhere in the model.
  def test_loop_find_by
    row = SqlxLoopModel.find_by({ id: 2 })
    assert_equal 2, row.id
    assert_equal "beta", row.name
  end

  # The multi-row shape rides the same path: fetch_many answers the
  # rows in the requested order, so an association reader needs no
  # hand-written accessors either.
  def test_loop_fetch_many
    rows = SqlxLoopModel.fetch_many({ id: [1, 2] }, order: :desc)
    assert_equal ["beta", "alpha"], rows.map(&:name)
  end

  # The declaration pair stays owned by the model as literal defs —
  # the accessor path adds no metaprogramming over declarations.
  def test_loop_declarations
    assert_equal "samples", SqlxLoopModel.table_name
    assert_equal [:id, :name], SqlxLoopModel.only_columns
  end

  # The counter shape rides the same path: the declared table's row
  # total comes back without record building, same as the plain path.
  def test_loop_count
    assert_equal 3, SqlxLoopModel.count
  end

  # The typed shape on this path: a cross-class reader whose sidecar
  # declares Array[SqlxLoopModel] compiles, so loop-generated
  # readers type through the sidecar like hand-written ones do.
  def test_loop_cross_class_typed_array
    rows = SqlxCrossReader.read_loop_rows
    assert_equal 2, rows.length
    assert_equal "alpha", rows[0].name
  end

  # String keys from a permit result reach the model constructor and
  # are normalized to the Symbol keys the reader loop uses.
  def test_loop_string_keys_are_normalized
    row = SqlxLoopModel.new(**{ "id" => 9, "name" => "nine" })
    assert_equal 9, row.id
    assert_equal "nine", row.name
  end

  # Entry validation: a keyword that is not a declared column
  # raises at initialize — a typo raises here, never a silent nil
  # from the accessor later.
  def test_loop_unknown_attribute_raises
    begin
      SqlxLoopModel.new(id: 1, naem: "typo")
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from SqlxLoopModel#initialize"
  end

  # A String typo is checked after normalization, so it cannot slip past
  # only_columns by carrying the other key spelling.
  def test_loop_unknown_string_attribute_raises
    begin
      SqlxLoopModel.new(**{ "id" => 1, "naem" => "typo" })
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from SqlxLoopModel#initialize"
  end

  # The one-way attribute normalizer keeps the later entry when the same
  # key appears as both a String and a Symbol, and leaves nested values
  # untouched.
  def test_attributes_normalize_mixed_keys_and_last_wins
    attrs = Sqlx::Attributes.normalize({ "id" => 1, name: "first", "name" => "last" })
    assert_equal({ id: 1, name: "last" }, attrs)
    assert_equal true, attrs.key?(:id)
    assert_equal false, attrs.key?("id")
  end

  # Partial construction: a column left out reads as nil — an
  # unselected column and a NULL value are the same answer.
  def test_loop_missing_attribute_is_nil
    row = SqlxLoopModel.new(id: 4)
    assert_equal 4, row.id
    assert_equal nil, row.name
  end
end

FixtureRunner.run(SqlxIterationTest, [
  "test_find_each_nil_conditions_walks_the_whole_table",
  "test_find_each_default_batch_size_walks_the_whole_table",
  "test_find_each_yields_model_records",
  "test_find_each_batch_size_one_hits_every_boundary",
  "test_find_each_exact_batch_size_does_not_repeat",
  "test_find_each_conditions_filter_rows",
  "test_find_each_id_condition_combines_with_the_cursor",
  "test_find_each_cursor_is_keyset_not_offset",
  "test_find_each_empty_result_yields_nothing",
  "test_find_each_empty_conditions_raises",
  "test_find_each_non_positive_batch_size_raises",
  "test_find_each_requires_a_block",
  "test_find_each_requires_id_projection",
  "test_find_each_base_raises",
  "test_find_each_break_stops_the_walk",
  "test_find_each_builds_one_batch_at_a_time",
  "test_find_in_batches_yields_batch_arrays",
  "test_find_in_batches_default_batch_size_is_one_batch",
  "test_find_in_batches_exact_batch_size_does_not_repeat",
  "test_find_in_batches_conditions_filter_rows",
  "test_find_in_batches_yields_model_records",
  "test_find_in_batches_cursor_is_keyset_not_offset",
  "test_find_in_batches_bulk_update_per_batch",
  "test_find_in_batches_empty_result_yields_nothing",
  "test_find_in_batches_empty_conditions_raises",
  "test_find_in_batches_non_positive_batch_size_raises",
  "test_find_in_batches_requires_a_block",
  "test_find_in_batches_requires_id_projection",
  "test_find_in_batches_base_raises",
  "test_find_in_batches_break_stops_the_walk",
  "test_find_in_batches_builds_one_batch_at_a_time",
  "test_loop_find_by",
  "test_loop_fetch_many",
  "test_loop_declarations",
  "test_loop_count",
  "test_loop_cross_class_typed_array",
  "test_loop_string_keys_are_normalized",
  "test_loop_unknown_attribute_raises",
  "test_loop_unknown_string_attribute_raises",
  "test_attributes_normalize_mixed_keys_and_last_wins",
  "test_loop_missing_attribute_is_nil"
])
