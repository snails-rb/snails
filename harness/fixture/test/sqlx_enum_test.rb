require_relative "test_helper"
require_relative "harness_runner"
require_relative "test_database"

# Sqlx::Base.enum (core) — a hand-written enum
# declaration validates once at load, answers label and value both
# ways from one source, and raises on the shapes that would alias
# silently. The bound writer (Enum#writer) rides here too:
# write is the declaration's counterpart, not a separate surface. setup owns
# a fresh table per case for the end-to-end walk.
class EnumTest < TestBase
  def setup
    TestDatabase.configure!("sqlx_enum")
    TestDatabase.drop_tables!("things")
    TestDatabase.exec("CREATE TABLE things (id INTEGER PRIMARY KEY, status INTEGER NOT NULL, updated_at DATETIME)")
    TestDatabase.exec("INSERT INTO things (status) VALUES (0), (1)")
    TestDatabase.drop_tables!("enum_widgets")
    TestDatabase.exec("CREATE TABLE enum_widgets (id INTEGER PRIMARY KEY, status INTEGER NOT NULL, created_at DATETIME, updated_at DATETIME)")
    TestDatabase.exec("INSERT INTO enum_widgets (id, status) VALUES (1, 0), (2, 1)")
  end

  def widget_cell(id, col)
    rows = Sqlx::Base.rows_by_sql("SELECT #{col} FROM enum_widgets WHERE id = ?", [id])
    rows.empty? ? nil : rows[0][col]
  end

  def cell(id, col)
    rows = Sqlx::Base.rows_by_sql("SELECT #{col} FROM things WHERE id = ?", [id])
    rows.empty? ? nil : rows[0][col]
  end

  def count_things
    rows = Sqlx::Base.rows_by_sql("SELECT COUNT(*) AS total FROM things")
    rows[0]["total"].to_i
  end

  # Declaration round trip: stored value → label and label → stored
  # value answer from the same declaration, in declaration order.
  def test_declaration_round_trip
    decl = Sqlx::Base.enum(:status, trialing: 0, active: 1)
    assert_equal "trialing", decl.label(0)
    assert_equal 1, decl.value("active")
    assert_equal 0, decl.value(:trialing)
    # A String column names the same column as the Symbol spelling.
    assert_equal "active", Sqlx::Base.enum("status", active: 1).label(1)
  end

  # A stored value no label names answers nil.
  def test_label_unknown_is_nil
    decl = Sqlx::Base.enum(:status, active: 1)
    assert_equal nil, decl.label(7)
  end

  # An unknown name raises — not a to_i fallback that would read as
  # the first stored value.
  def test_value_unknown_raises
    begin
      Sqlx::Base.enum(:status, active: 1).value("bogus")
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Enum#value"
  end

  # `value` answers only for a declared label, as a Symbol or a String.
  # The stored-value spelling ("1") is not a label and raises like any
  # unknown name — casting it is the integer-column condition cast's job.
  def test_value_is_label_only
    decl = Sqlx::Base.enum(:status, active: 1)
    assert_equal 1, decl.value("active")
    assert_equal 1, decl.value(:active)
    begin
      decl.value("1")
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Enum#value for a stored-value spelling"
  end

  # label? is the predicate form: a matching stored value answers true, a
  # different stored value or an unknown raw answers false, and the label
  # half stays strict so a declaration rename cannot make every
  # predicate answer false forever.
  def test_label_predicate
    decl = Sqlx::Base.enum(:status, trialing: 0, active: 1)
    assert_equal true, decl.label?(0, :trialing)
    assert_equal true, decl.label?(1, "active")
    assert_equal false, decl.label?(1, :trialing)
    assert_equal false, decl.label?(7, :trialing)
  end

  # A label the declaration no longer carries raises at the first
  # predicate call — the strict edge the strict label half exists for.
  def test_label_predicate_unknown_label_raises
    begin
      Sqlx::Base.enum(:status, active: 1).label?(1, :draft)
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from Enum#label?"
  end

  # Load-time validation: the shapes that would drift or alias silently
  # if the declaration were two parallel constants.
  def test_declaration_rejects_invalid_forms
    bad = [
      {},
      { "active" => 1 },
      { active: "1" },
      { active: 1, also_active: 1 }
    ]
    i = 0
    while i < bad.length
      begin
        Sqlx::Base.enum(:status, bad[i])
      rescue ArgumentError
        i += 1
        next
      end
      raise "expected ArgumentError for declaration #{i}"
    end
  end

  # The standard form end to end: declaration → reader → predicate →
  # bang writer through the declaration's `writer` factory — the
  # writer stores the label's value and sets updated_at.
  def test_enum_declaration_end_to_end
    assert_equal "active", EnumShapeModel.status_label(2)
    assert_equal true, EnumShapeModel.active?(2)
    assert_equal false, EnumShapeModel.active?(1)
    assert_equal nil, cell(1, "updated_at")
    EnumShapeModel.pause!(1)
    assert_equal "paused", EnumShapeModel.status_label(1)
    assert_equal false, cell(1, "updated_at").nil?
  end

  # The writer factory lives on the declaration, so the call site
  # reads from the same STATUS receiver the readers use — no separate
  # factory, no declaration passed back in.
  def test_enum_writer_from_declaration
    assert_equal true, EnumShapeModel::STATUS.writer(
      table: "things"
    ).is_a?(Sqlx::EnumWriter)
    EnumShapeModel.unpause!(2)
    assert_equal "trialing", EnumShapeModel.status_label(2)
  end

  # The writer answers nil: the RETURNING row only proves the row existed,
  # and the caller already knows the value it stored.
  def test_enum_writer_answers_nil
    assert_equal nil, EnumShapeModel::STATUS.writer(
      table: "things"
    ).write!(1, :paused)
  end

  # An unknown label raises through the bound declaration before any
  # SQL runs — a redeclared enum cannot write a stale stored value.
  def test_enum_writer_unknown_label_raises
    begin
      EnumShapeModel::STATUS.writer(
        table: "things"
      ).write!(1, :bogus)
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from EnumWriter#write!"
  end

  # A row the id does not match raises, like `update!`: the bang answers
  # nil only for a write that landed, so a missing row never looks like a
  # successful transition.
  def test_enum_writer_missing_row_raises
    assert_equal 2, count_things
    begin
      EnumShapeModel.pause!(99)
    rescue Sqlx::RecordNotFound
      assert_equal 2, count_things
      return
    end
    raise "expected Sqlx::RecordNotFound from EnumWriter#write!"
  end

  # Generated members end to end on a real model instance: the generator's
  # label reader and predicate read the stored value, and the bang write
  # lands in the table and syncs the instance, so the same object answers
  # for the new state.
  def test_generated_enum_members_end_to_end
    widget = EnumWidget.new(id: 1, status: 0)
    assert_equal "draft", widget.status
    assert_equal true, widget.draft?
    assert_equal false, widget.published?
    widget.published!
    assert_equal "published", widget.status
    assert_equal true, widget.published?
    assert_equal 1, widget_cell(1, "status")
    assert_equal false, widget_cell(1, "updated_at").nil?
  end

  # A generated bang writer for a row that does not exist raises, and the
  # failed write leaves the instance's state untouched.
  def test_generated_enum_bang_missing_row_raises
    widget = EnumWidget.new(id: 99, status: 0)
    begin
      widget.published!
    rescue Sqlx::RecordNotFound
      assert_equal true, widget.draft?
      return
    end
    raise "expected Sqlx::RecordNotFound from a generated bang writer"
  end
end

# The standard-form model: the declaration owns the mapping and
# the writer factory, and each member is the one-liner the
# `enum` @example spells out.
class EnumShapeModel < Sqlx::Base
  STATUS = enum(:status, trialing: 0, active: 1, paused: 2)

  def self.from_row(row)
    row["status"]
  end

  def self.status_label(id)
    STATUS.label(one_by_sql("SELECT status FROM things WHERE id = ?", [id]))
  end

  def self.active?(id)
    status_label(id) == "active"
  end

  def self.pause!(id)
    STATUS.writer(table: "things").write!(id, :paused)
  end

  def self.unpause!(id)
    STATUS.writer(table: "things").write!(id, :trialing)
  end
end

FixtureRunner.run(EnumTest, [
  "test_declaration_round_trip",
  "test_label_unknown_is_nil",
  "test_value_unknown_raises",
  "test_value_is_label_only",
  "test_label_predicate",
  "test_label_predicate_unknown_label_raises",
  "test_declaration_rejects_invalid_forms",
  "test_enum_declaration_end_to_end",
  "test_enum_writer_from_declaration",
  "test_enum_writer_answers_nil",
  "test_enum_writer_unknown_label_raises",
  "test_enum_writer_missing_row_raises",
  "test_generated_enum_members_end_to_end",
  "test_generated_enum_bang_missing_row_raises"
])
