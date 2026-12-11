# Columns and Types

A model declares its table and nothing else. The columns, their readers, and the lists that drive type conversion are generated from `db/schema.sql` into `gen/model_columns.rb`. Treat that file as generated: edit the schema or the model, never the generated file.

## What the generator writes

For a `posts` table with an id, text columns, timestamps, a boolean flag, a date, and a JSON column, the generated file contains one module per model:

```ruby
module GeneratedModelColumns
  module Post
    COLUMNS = %w[id title body published_on published detail created_at updated_at]
    def only_columns = COLUMNS.map { |c| c.to_sym }
    def datetime_columns = %w[created_at updated_at]
    def date_columns = %w[published_on]
    def boolean_columns = %w[published]
    def json_columns = %w[detail]
    def integer_columns = %w[id]
  end
end

module GeneratedModelReaders
  module Post
    def id = read_attribute(:id)
    def title = read_attribute(:title)
    def body = read_attribute(:body)
    def published_on = read_attribute(:published_on)
    def published = read_attribute(:published)
    def detail = read_attribute(:detail)
    def created_at = read_attribute(:created_at)
    def updated_at = read_attribute(:updated_at)
  end
end

class Post
  COLUMNS = GeneratedModelColumns::Post::COLUMNS
  extend GeneratedModelColumns::Post
  include GeneratedModelReaders::Post
end
```

`bin/dev` and `bin/test` run the generator before the build, so a schema change or a new model reaches the readers on the next run. `snails gen-model-columns --check` reports a stale pair without writing. A model outside `app/models/` is reported and skipped — move it under `app/models/`.

## What each list converts

The generated lists define the type mapping between the database and Ruby:

| Declaration | Column types | Read as | Write input |
|---|---|---|---|
| `only_columns` | every column | raw adapter value for columns in no other list | raw Ruby value |
| `datetime_columns` | `TIMESTAMP`, `DATETIME` | `Time` | `Time` |
| `date_columns` | `DATE` | `Date` | `Date` |
| `boolean_columns` | `BOOL*` | `true` / `false` / `nil` | `true` / `false` / `nil` |
| `json_columns` | `JSON`, `JSONB` | decoded Hash/Array/scalar | any JSON value |
| `integer_columns` | `INTEGER`, `BIGINT`, `SMALLINT`, `SERIAL`, `BIGSERIAL` | raw adapter value | raw value; String condition values cast |

A `datetime` column read from SQLite text goes through the stored-time parser and comes back in the app's time zone. A `date` column reads through `String#to_date`. The generator loads the optional date codec only when some model projects a `DATE` column. A boolean is stored as `1`/`0` on SQLite and read back as `true`/`false`; a NULL stays `nil`. A JSON column is encoded on every write and decoded on every read, so app code hands over a Hash and reads a Hash. A value JSON can't represent — a `Time`, for example — raises at the write instead of being stringified into the column.

A nullable boolean reads `nil` for NULL. The generated `.rbs` type follows the schema: a nullable `BOOL` column is `bool?`, and a `NOT NULL` column is `bool`. Keep that type in a model's own `.rbs` when the model overrides the reader.

`integer_columns` is the condition cast list, not a conversion applied when a record is built. A String condition value for a declared column is parsed as a decimal integer before it binds; a non-decimal value raises `Sqlx::CastError`. The literal `where_clause` renderer and raw SQL don't apply the cast. A model that declares a boolean, datetime, date, or json column keeps that type even when the schema backs it with `INTEGER`. Its declaration list wins.

The built-in timestamp pair is special in one way: `create!` and `update!` fill a declared `created_at`/`updated_at` the caller left out. A table without those columns is legal and gets no timestamp.

## Readers and overrides

The generated reader is a plain method over `read_attribute`. A model that defines the same method itself wins, and the generator leaves that reader out of both the generated Ruby and the `.rbs`. That is how a model adds a derived value:

```ruby
class Post < Sqlx::Base
  def self.table_name = "posts"

  def summary = title.to_s[0, 40]
end
```

A model can replace a declaration when the default is wrong for its table. The list replaces the default wholesale, so spell the whole default again if you keep part of it:

```ruby
class Event < Sqlx::Base
  def self.table_name = "events"
  def self.datetime_columns = %w[created_at updated_at started_at ended_at]
end
```

`from_row` copies every `only_columns` entry and then applies the declared conversions. A conversion naming a column outside `only_columns` raises — only the built-in timestamp pair may be absent. If you hand-write a narrower SELECT, declare the narrowed columns or override `from_row`. A record built from a SELECT that omits a declared date, boolean, JSON, or extra datetime column raises `ArgumentError` unless you narrow the lists or override `from_row`.

A model that needs more than the five declarations overrides `from_row`. It receives one name-keyed row and returns one record:

```ruby
def self.from_row(row)
  new(id: row["id"], title: row["title"], body: row["body"])
end
```

## Enums

An integer column with a fixed set of labels can declare a validated enum. The declaration names its column and stores the mapping once. The column generator reads the declaration and generates the members into `gen/model_columns.rb`, beside the column readers:

```ruby
class Post < Sqlx::Base
  STATUS = enum(:status, draft: 0, published: 1, archived: 2)

  def self.table_name = "posts"
end
```

For each enum, the generated file carries a label reader for the column, one predicate per label, and one bang writer per label:

```ruby
def status = ::Post::STATUS.label(read_attribute(:status))
def published? = ::Post::STATUS.label?(read_attribute(:status), :published)
def published!
  ::Post::STATUS.writer(table: "posts").write!(id, :published)
  @attrs[:status] = ::Post::STATUS.value(:published)
end
```

Edit the declaration or the schema, never the generated file. A member the model defines itself wins over the generated one, as with column readers. The bang writer syncs `@attrs` after the write, so the predicates on the same instance answer for the new state. A table without `updated_at` gets no bang writers: the writer stamps `updated_at`, so the generator omits them instead of generating a write that fails at the driver.

`enum` rejects a column that is neither a Symbol nor a String, an empty declaration, a non-Symbol label, a non-Integer value, and a repeated value at load. The generator also refuses a column that is not in the schema or not an integer column, a label that cannot name a method, and two enums whose labels would generate the same method. `label` returns `nil` for an unknown stored value; `value` and the predicate raise for a label the declaration no longer declares, and `value` accepts labels only. `writer(...).write!` updates the column and `updated_at` in one statement, matching the row by id, and raises `Sqlx::RecordNotFound` when no row has that id. When a multi-column write passes a status through `update!`, convert the label with `STATUS.value(...)` instead of writing the stored integer as a literal.

## The `.rbs` sidecar

`gen/model_columns.rbs` is written beside the Ruby file. It gives each generated reader its column type, so the compiler can check a caller against the schema. A model method that overrides a generated reader declares its own type. Add it to the model's `.rbs` when the value differs from the column type.

The file is input to the compiler, not a portable RBS definition. It only restores the type each generated reader loses through `read_attribute`. The inherited reads (`find`, `find_by`, `fetch_many`) and a model's association reader are inferred from the Ruby source. A tool that reads only `.rbs` files sees the generic `Sqlx` signatures for those methods. Types that belong to your app, such as a controller's `@post`, go in your own `.rbs` when a separate checker needs them.

[Querying](10-querying.md) covers the reads and writes these columns feed.
