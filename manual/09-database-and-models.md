# Database and Models

Your app talks to SQLite or PostgreSQL through plain model classes. A model names its table, and the inherited reads and writes operate on the table. There's no ORM layer, no association graph, and no callback chain between you and the SQL.

## Declare a model

A model names its table and nothing else. The columns come from `db/schema.sql` and the generated `gen/model_columns.rb`:

```ruby
class Comment < Sqlx::Base
  def self.table_name = "comments"
end
```

Put model files under `app/models/` (subfolders are fine). The generator reads the schema and attaches column readers, `only_columns`, and the type lists. A model outside that folder is reported and skipped. When the schema changes, re-run the migration flow and the next build regenerates the readers — see [Columns and Types](11-columns-and-types.md).

A model may add class methods and instance methods for its own domain. It doesn't declare columns, associations, callbacks, or validations. Validation belongs to [Forms and Validation](13-forms.md). The database constraint is the final check.

## Read and write

Conditions are plain hashes with Symbol keys. Attribute hashes accept String or Symbol keys; the model constructor and write methods normalize String keys to Symbols, so a `params.permit` result can go straight to `create!` or `update!`.

```ruby
Post.create!({ title: "hello", body: "world" })   # returns the stored row
Post.create!({ "title" => "hello", "body" => "world" })
Post.find_by({ title: "hello" })                  # the first match, or nil
Post.count                                         # every row
Post.count({ title: "hello" })                     # matching rows
```

`create!` returns the stored record and fills a declared `created_at`/`updated_at` the caller left out. It raises when the database refuses the row — there's no silent-failure path on writes.

```ruby
Post.update!(@post.id, { title: "new title" })   # returns the re-read row
Post.delete!(@post.id)                           # returns the deleted-row count
```

`update!` raises `Sqlx::RecordNotFound` for an id that doesn't exist. The unknown id becomes a 404 through the controller's rescue (see [Error Handling](20-error-handling.md)), never a silent insert. `delete!` returns `0` for an unknown id. The caller's lookup decides whether that is a 404.

An empty conditions hash isn't a question you can ask: `find_by({})` refuses because a blank condition would quietly match everything. The bulk methods use `nil` to mean the whole table. [Querying](10-querying.md) covers every condition form.

## Query across tables

Two records that belong together use the same query methods — the second query is scoped by the first one's id:

```ruby
post = Post.find_by({ title: "hello" })
post.comments                              # this post's comments
Comment.fetch_many({ post_id: post.id }, order: :asc)
```

`fetch_many` takes the same conditions as `find_by` and returns every match. The association reader is an ordinary method. There's no generated association and no lazy loading.

## Define the reads your app needs

The demo app that `--scaffold` adds shows the pattern. A model adds only the reads it needs, like `Post.all`:

```ruby
class Post < Sqlx::Base
  def self.table_name = "posts"

  def self.all
    find_by_sql("SELECT " + projection + " FROM \"posts\" ORDER BY \"id\" DESC")
  end
end
```

`all` is newest-first here because a whole-table read with an order is your decision, not the framework's. `projection` is the model's quoted column list, so a raw read and the inherited reads use the same column list.

A model can subclass another model instead of `Sqlx::Base` directly — for example, shared query methods on an `ApplicationRecord` base. The generator follows the chain: a class in the chain with no `table_name` is an abstract base and gets no generated columns, and the concrete model declares its own `table_name` as usual. Type-override lists (`datetime_columns` and friends) are read from each model's own body, so declare them on the model whose table they describe.

## Remove a parent and its children

There are no cascading associations. A cascade is app SQL, written where you can read it:

```ruby
class Post < Sqlx::Base
  def self.table_name = "posts"

  def self.delete!(id)
    Comment.delete_all!({ post_id: id })
    Sqlx::Database.exec_write('DELETE FROM "posts" WHERE "id" = ?', [ id ])["count"]
  end
end
```

The comment delete goes through the inherited `delete_all!`. The post delete writes its own DELETE because the inherited methods arrive through `extend`, so `super` doesn't reach them. A foreign key in the schema is still the stronger guarantee when the adapter enforces it.

## Enums and transactions

An integer column with a fixed label set uses `enum`. A multi-statement unit uses a transaction. Both are covered where they belong: [Columns and Types](11-columns-and-types.md) for the enum declaration, [Querying](10-querying.md) for `Sqlx::Base.transaction`.

`Sqlx`'s full read and write surface is in [Querying](10-querying.md). [Columns and Types](11-columns-and-types.md) covers the generated readers behind a model.
