# Coming from Rails

If you know Rails, you already know most of Snails. You declare routes the same way, controllers respond with JSON instead of server-rendered views, and models are plain classes over your tables. This chapter translates the Rails habits you bring: where routes live now, what replaces Active Record, and which Rails features you won't find here.

## What stays the same

- Routes live in `config/routes.rb` and use the same declarations — `get`, `post`, `put`, `delete`, `resources`, and `resource`.
- Controllers are classes with actions, and parameters arrive in a String-keyed hash.
- The database changes the same way: a numbered file under `db/migrate/`, applied in order, with a schema dump your tests load. See [Migrations](12-migrations.md).
- A test suite runs with one command: `bin/test`. See [Testing](24-testing.md).

## What changes

| In Rails | In Snails |
|---|---|
| Views and templates | Nothing renders HTML on the server. Your app responds with JSON (see [Routes and Controllers](06-routes-and-controllers.md)) |
| Active Record models | Plain model classes over your tables (see [Database and Models](09-database-and-models.md)) |
| `Gemfile` and Bundler | `spin.toml` declares what the build needs |
| A server process you install | One native binary that includes the server |
| Asset pipeline | Not needed — there is nothing to compile for the browser |
| `ActionController::Parameters` | A String-keyed Hash whose values keep the request's types, with the `require`/`permit`/`expect` reads (see [Requests and Parameters](07-requests-and-parameters.md)) |
| `rails generate` | `snails generate`, with one generator: `job_queue` |
| `rails db:migrate` | `snails migrate apply`, with `load` for first setup |
| `rails test` | `bin/test` |
| `perform_later` and job callbacks | `ActiveJob.enqueue`, `schedule`, and `recurring`; one class-side `perform` (see [Background Jobs](15-background-jobs.md)) |

The frontend is a separate SPA or native app. Cookies, signed cookies, and CORS are built in.

## What isn't here

Some Rails features you may reach for don't exist here, by design:

- No model callbacks, associations, or validations on the database layer — validation lives in form objects instead (see [Forms and Validation](13-forms.md)).
- No HTML view helpers, CSRF tokens, or session store — the framework is API-only by design. Cookies are part of HTTP: the `cookies` jar reads request cookies and writes `Set-Cookie` headers. If you need sessions, implement them in your app.
- No gems in the runtime sense — your app and the framework compile together into one binary.
- No `rescue_from`. A controller rescues in an action, or overrides `process_action` for an app-wide response (see [Error Handling](20-error-handling.md)).
- No `ActiveSupport::Concern`, `included do`, or `class_methods`. A concern is a plain module. Write the methods it adds.
- No `before_action` inheritance. Registration belongs to the controller class that writes it, not to its subclasses. Declare the filter on each controller that needs it, or share the method through a parent.
- No class-instance-variable inheritance. A value set on a parent class isn't copied to a subclass. Use a module constant or an explicit method.

The list follows from the design decisions in [The Snails Design](https://snails-rb.org/blog/the-snails-design/).

Snails supports fewer ActiveSupport helpers than Rails. The helpers that do exist are listed in [Ruby Helpers](19-ruby-helpers.md). A call to something outside that list fails at build time instead of silently doing nothing.

## Next chapters

When you reach for a Rails feature, the replacement is usually one chapter away:

- Request input: [Requests and Parameters](07-requests-and-parameters.md)
- Queries and transactions: [Querying](10-querying.md)
- Schema dumps and migrations: [Migrations](12-migrations.md)
- Auth challenges: [Authentication](08-authentication.md)
- Cache: [Caching](18-caching.md)
- Errors: [Error Handling](20-error-handling.md)

When the replacement isn't there, the [FAQ](28-faq.md) says what isn't included, and [Troubleshooting](27-troubleshooting.md) covers the errors a Rails habit usually produces.
