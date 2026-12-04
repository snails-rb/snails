require_relative "../test_helper"
require_relative "../test_database"
require_relative "../harness_runner"

# Sqlx::Base shared fixtures — the test models and the per-case table set
# used by the split contract files. Only those files require this support,
# so the other selected bundles do not analyze the model fixtures.

class SqlxCaptureModel < Sqlx::Base
  def self.calls
    @calls ||= 0
  end

  def self.reset
    @calls = 0
  end

  def self.from_row(row)
    @calls += 1
    row["name"]
  end

  # The declaration pair behind the inherited find_by: the model
  # owns table and column list, the core method owns the assembly —
  # no per-model find_by override exists here on purpose.
  def self.table_name = "samples"
  def self.only_columns = [:name]
  def self.integer_columns = %w[id]

  # The spec-only all, in the recipe shape from the spec comment:
  # the walk stays in the model so the element type converges.
  def self.all = find_by_sql("SELECT name FROM samples")
end

# The reserved-word model behind the quoting check: its single
# column `order` cannot appear in SQL unquoted, so a find_by that
# returns a row proves the core assembly quotes identifiers.
class SqlxReservedModel < Sqlx::Base
  def self.table_name = "ordered_items"
  def self.only_columns = [:order]

  def self.from_row(row)
    row["order"]
  end
end

# The wrapper-free multi-row fixture: from_row yields a record (the
# object element the typed-array refusal class needed), and a reader
# in another class calls the inherited walk cross-class — the sidecar
# .rbs declares its Array[<Model>] return, which the specialized walk
# must satisfy at compile time.
class SqlxRowModel < Sqlx::Base
  attr_reader :name

  def initialize(name)
    @name = name
  end

  def self.table_name = "samples"
  def self.only_columns = [:name]

  def self.from_row(row)
    SqlxRowModel.new(row["name"])
  end
end

# The hash-backed accessor path: no Struct and no hand-written
# initialize — the literal accessor loop generates the readers
# (spinel unrolls the class-body literal `%w[].each` +
# define_method form), core's generic initialize stores the row,
# and every read routes through the core-owned read_attribute seam, so
# the storage behind the readers can change without touching this
# model.
class SqlxLoopModel < Sqlx::Base
  %w[id name].each do |n|
    define_method(n) { read_attribute(n) }
  end

  def self.table_name = "samples"
  def self.only_columns = [:id, :name]

  def self.from_row(row)
    new(id: row["id"], name: row["name"])
  end
end

class SqlxCrossReader
  def self.read_samples
    SqlxRowModel.find_by_sql("SELECT name FROM samples ORDER BY id")
  end

  def self.read_by_name(name)
    SqlxRowModel.fetch_many({ name: name })
  end

  def self.read_loop_rows
    SqlxLoopModel.fetch_many({ id: [1, 3] }, order: :asc)
  end
end

# The batch-walk fixture: only_columns carries the id cursor, and
# from_row counts calls so a test can prove the walk builds one batch
# at a time instead of the whole table up front.
class SqlxEachModel < Sqlx::Base
  def self.calls
    @calls ||= 0
  end

  def self.reset
    @calls = 0
  end

  def self.from_row(row)
    @calls += 1
    row["name"]
  end

  def self.table_name = "samples"
  def self.only_columns = [:id, :name]
end

# The write-entry model: the hash-backed path over the fixture with
# both declared timestamps and a UNIQUE email, so create!/update!
# setting the timestamps, the UNIQUE check, and the re-read all ride one
# declaration pair. No from_row: the built-in timestamps convert by
# default.
class SqlxWriteEntryModel < Sqlx::Base
  %w[id name email created_at updated_at].each do |n|
    define_method(n) { read_attribute(n) }
  end

  def self.table_name = "write_entries"
  def self.only_columns = [:id, :name, :email, :created_at, :updated_at]
end

# The default-record-building fixture: no from_row on the model — the
# inherited walk copies the projected columns and converts the
# declared datetime list (the option replaces the default timestamp
# pair, so it spells both timestamps plus the extra seen_at) and the
# boolean flag. A model carries a from_row method only when its row
# needs more than the declaration.
class SqlxDeclaredModel < Sqlx::Base
  %w[id name created_at seen_at flag].each do |n|
    define_method(n) { read_attribute(n) }
  end

  def self.table_name = "declared_samples"
  def self.only_columns = [:id, :name, :created_at, :seen_at, :flag]
  def self.datetime_columns = %w[created_at updated_at seen_at]
  def self.boolean_columns = %w[flag]
  # The schema backs both columns with INTEGER; the boolean declaration
  # above wins for flag, so a true/false condition keeps its type.
  def self.integer_columns = %w[id flag]
end

# The fixture without timestamps: the built-in timestamps are always legal
# datetime columns, and this table has neither — the default
# record building must pass them by (not raise) instead of demanding
# columns the model never declared.
class SqlxStamplessModel < Sqlx::Base
  %w[id name].each do |n|
    define_method(n) { read_attribute(n) }
  end

  def self.table_name = "samples"
  def self.only_columns = [:id, :name]
end

# The declaration-typo fixture: its datetime exception names a
# column outside only_columns, so the default record building must fail
# raises instead of staying raw silently (only the built-in timestamps are
# exempt from the check).
class SqlxBadDeclaredModel < Sqlx::Base
  def self.table_name = "declared_samples"
  def self.only_columns = [:id, :name]
  def self.datetime_columns = %w[bogus_at]
end

# The upsert fixture model: a table with no primary key — identity is
# the series key, which is what upsert_all!'s required conflict
# target is for.
class PlainSeries < Sqlx::Base
  def self.table_name = "plain_series"
  def self.only_columns = [ :ts, :service, :metric, :kind, :value ]
end

# The json declaration fixture: the write entries encode the declared
# column and the default from_row decodes it, so the caller only ever
# hands over and receives logical values.
class SqlxJsonModel < Sqlx::Base
  %w[id name detail].each do |n|
    define_method(n) { read_attribute(n) }
  end

  def self.table_name = "json_samples"
  def self.only_columns = [:id, :name, :detail]
  def self.json_columns = %w[detail]
end

# The json declaration-typo fixture: its exception names a column
# outside only_columns, so the default record building must raise
# instead of returning raw text under the declared name.
class SqlxBadJsonModel < Sqlx::Base
  def self.table_name = "json_samples"
  def self.only_columns = [:id, :name]
  def self.json_columns = %w[bogus]
end

# The undeclared json fixture: the model keeps the column raw — the
# default json list is empty and neither entry touches the value.
class SqlxRawJsonModel < Sqlx::Base
  %w[id name detail].each do |n|
    define_method(n) { read_attribute(n) }
  end

  def self.table_name = "json_samples"
  def self.only_columns = [:id, :name, :detail]
end

# The text-id fixture: a URL-style key stored as TEXT. The model leaves
# integer_columns empty, so "1-welcome" stays an exact key.
class SqlxTextIdModel < Sqlx::Base
  def self.table_name = "text_ids"
  def self.only_columns = [:id, :name]

  def self.from_row(row)
    row["name"]
  end
end

class SqlxTestBase < TestBase
  def setup
    TestDatabase.configure!("sqlx_base")
    TestDatabase.drop_tables!("samples", "ordered_items", "write_entries", "declared_samples", "plain_series", "json_samples", "text_ids")
    TestDatabase.exec("CREATE TABLE samples (id INTEGER PRIMARY KEY, name TEXT NOT NULL, tag TEXT)")
    TestDatabase.exec("INSERT INTO samples (name) VALUES ('alpha'), ('beta'), ('gamma')")
    # `order` is reserved: it needs quoting even in DDL, so this
    # table is the fixture for the core assembly's identifier
    # quoting.
    TestDatabase.exec('CREATE TABLE ordered_items (id INTEGER PRIMARY KEY, "order" TEXT NOT NULL)')
    TestDatabase.exec('INSERT INTO ordered_items ("order") VALUES (\'asc\')')
    # The write-entry fixture: both declared timestamp columns plus a
    # UNIQUE email, so the timestamps create!/update! set and the UNIQUE check
    # ride on one declaration pair.
    TestDatabase.exec("CREATE TABLE write_entries (id INTEGER PRIMARY KEY, name TEXT NOT NULL, email TEXT UNIQUE, created_at DATETIME NOT NULL, updated_at DATETIME NOT NULL)")
    # The default-record-building fixture: no model method converts
    # anything — the declaration pair below is the whole contract.
    TestDatabase.exec("CREATE TABLE declared_samples (id INTEGER PRIMARY KEY, name TEXT NOT NULL, created_at DATETIME, seen_at DATETIME, flag INTEGER)")
    TestDatabase.exec("INSERT INTO declared_samples (name, created_at, seen_at, flag) VALUES ('alpha', '2026-10-05 17:32:02.443000', '2026-10-06 08:00:00.000000', 1), ('beta', NULL, NULL, 0), ('gamma', NULL, NULL, NULL)")
    # The upsert fixture: a primary-key-less table — the series key
    # is the identity — plus a second unique index an upsert
    # targeting the series key must NOT swallow (it still raises).
    TestDatabase.exec("CREATE TABLE plain_series (ts TEXT NOT NULL, service TEXT NOT NULL, metric TEXT NOT NULL, kind TEXT, value REAL)")
    TestDatabase.exec("CREATE UNIQUE INDEX idx_plain_series_key ON plain_series (ts, service, metric)")
    TestDatabase.exec("CREATE UNIQUE INDEX idx_plain_series_metric ON plain_series (metric)")
    # The json fixture: a JSON-typed column exercises the codec both ways —
    # stored text survives a re-read, and a scalar number comes back
    # equal.
    TestDatabase.exec("CREATE TABLE json_samples (id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE, detail JSON)")
    # The text-primary-key fixture: an id that is a URL-style key, not a
    # database integer. The model leaves integer_columns empty, so the lookup
    # stays exact-string.
    TestDatabase.exec("CREATE TABLE text_ids (id TEXT PRIMARY KEY, name TEXT NOT NULL)")
    TestDatabase.exec("INSERT INTO text_ids (id, name) VALUES ('1-welcome', 'slug')")
    SqlxCaptureModel.reset
    SqlxEachModel.reset
  end
end
