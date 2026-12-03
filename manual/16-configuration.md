# Configuration

A Snails app has two settings files with different roles. `config/application.rb` holds the app's own settings as reader methods: the app's name and version, the signing key and zone readers, and any setting the app adds. `config/environment.rb` holds the settings that depend on the mode: the time zone, the logger, the job queue adapter, the mail delivery class, and the boot hooks. The split gives each setting one home, so its location tells you whether it affects a value or the process wiring.

## Values live in config/application.rb

The generated file reopens `Snails::Application` and declares the app's name. Add a value by adding a reader:

```ruby
module Snails
  class Application
    def app_name
      "billing"
    end

    def version
      "1.4.2"
    end
  end
end
```

Read it through `Snails.app`:

```ruby
Snails.app.app_name       # "billing"
Snails.app.version        # "1.4.2"
```

The framework supplies these defaults when an app declares none:

| Reader | Default | Notes |
|---|---|---|
| `app_name` | `"app"` | The server banner and container name. `snails new` fills this in. |
| `secret_key_base` | reads `SECRET_KEY_BASE` | Raises when unset or empty. `Snails::MessageVerifier` and `cookies.signed` read it. Override when the key comes from a secret manager. |
| `time_zone` | `"UTC"` | Read-only; set it with `Snails.time_zone = "Seoul"` in `config/environment.rb`. |
| `version` | `nil` | No default. Declare it when the app has a version; a log record omits it otherwise. |
| `revision` | `ENV["REVISION"]`, then a `REVISION` file | Memoized for the process. There is no git fallback — a binary may run without the repository. |

Values are read at call time. A deployment can set `REVISION=...` without rebuilding. A process that reads it once keeps that value.

### App settings

Add an app setting as a reader method under `config/application.rb`. The method name states the contract:

| Method | Contract |
|---|---|
| `name` | Optional or defaulted. Returns `nil` when the app has no value. |
| `name!` | Required. Raises when the app has no value. |
| `name?` | Boolean feature flag. |
| `name_configured?` | `true` when both values of an optional pair are present. |

Read `ENV` only in this file, convert the value to the type the app uses, and keep the default in the method:

```ruby
module Snails
  class Application
    def payments_key
      value = ENV.fetch("PAYMENTS_KEY", "")
      value.empty? ? nil : value
    end

    def payments_key!
      payments_key || raise(ArgumentError, "PAYMENTS_KEY is missing")
    end

    def payments_timeout_seconds
      raw = ENV.fetch("PAYMENTS_TIMEOUT_SECONDS", "")
      raw.empty? ? 5 : Integer(raw)
    end
  end
end
```

App code reads `Snails.app.payments_key` and `Snails.app.payments_timeout_seconds`; it does not read `ENV` for its own settings. `config/environment.rb` reads the same methods and uses the values to build policies, transports, and adapters. It does not write to `ENV`.

### Check settings at startup

`Snails.app.validate_settings!` is an optional hook. Snails never calls it: the framework does not know which app settings are required, and the app owns when the check runs. An app that wants a startup check overrides the method and calls it from a place the app owns:

```ruby
# config/application.rb
module Snails
  class Application
    def validate_settings!
      payments_timeout_seconds
    end
  end
end

# config/environment.rb
Snails.app.validate_settings! if Snails.env.production?
```

The base method does nothing, so an override replaces it rather than calling `super`. Required values that no check reads still raise when their reader is called.

## Wiring lives in config/environment.rb

This file runs once at boot, after the framework and every app file. The generated file sets the time zone, selects the process queue, and registers the test mail capture:

```ruby
Snails.time_zone = "UTC"

ActiveJob.queue_adapter = ActiveJob::ProcessQueue

ActionMailer::Base.delivery_method = ActionMailer::DeliveryLog if Snails.env.test?
```

A time-zone name is resolved and validated here. `"Seoul"` and `"Asia/Seoul"` both name the same zone. An unknown name raises at boot, so a typo can't leave the process silently in UTC. Change this line rather than setting `TZ` in the environment — `TZ` is process-global and the framework sets it from this setting.

The logger settings, the mail provider, and any boot override belong here too. A cross-origin (CORS) policy also belongs here; [Routes and Controllers](06-routes-and-controllers.md) covers the policy. The file is app-owned. `snails sync` never rewrites it.

Use the readers from `config/application.rb` for app settings. Do not read or write `ENV` here; the app's own environment reads belong in `config/application.rb`.

## Boot order

`main.rb` is the entry point. It requires `config/boot.rb`, which requires the framework boot order, and the order ends by requiring the app's own files:

```text
main.rb
  config/boot.rb            require snails-core/boot/all
    framework                 Snails framework
    config/database.rb        one adapter
    config/application.rb     app values
    config/routes.rb          route table
    config/codegen.rb         gen/* require lists
    config/environment.rb     app wiring
```

`config/database.rb` must require exactly one backend — sqlite or PostgreSQL — because the compiler keeps only the required adapter in the binary:

```ruby
require_relative "../snails-core/database/sqlite"
```

Switch adapters by changing that one line and generating the matching migration. `config/codegen.rb` is the app's require list: it lists the `gen/*` files, which the generator refreshes from the folders. Don't hand-maintain `gen/`. Add the app file and let the next `bin/dev` or `bin/test` pick it up.

`Snails.root` is the app root as a path value. The server runs with the app root as its working directory, so it is `"."` and joins cleanly:

```ruby
"#{Snails.root}/tmp"                     # "./tmp"
Snails.root.join("tmp", "mail").to_s     # "./tmp/mail"
```

## Environment variables

The app doesn't read `.env`. Copy `.env.sample` to `.env`, uncomment what you need, and source it before the command:

```sh
cp .env.sample .env
set -a
. ./.env
set +a
```

The table lists the variables Snails reads. Your app's own variables are read in `config/application.rb`.

| Variable | Applies to | Meaning |
|---|---|---|
| `SNAILS_ENV` | all | `development` (default), `test`, `staging`, `production` |
| `PORT` | server | Listen port; `--port` overrides it. Default `3000` |
| `WORKERS` | server | Accepted for compatibility; the server runs one process |
| `SPINEL_WORKERS` | server | OS worker threads per process, counting main. Unset uses one OS worker per core plus main; a one-core host that also runs jobs should set it to 3 |
| `SECRET_KEY_BASE` | all | Signing key read by `Snails.app.secret_key_base`, `Snails::MessageVerifier`, and `cookies.signed` |
| `REVISION` | all | Deployment identifier, ahead of a `REVISION` file |
| `DATABASE_PATH` | sqlite | Database file; relative paths resolve from the app root. Default `storage/development.sqlite3` |
| `DATABASE_POOL_SIZE` | sqlite, PostgreSQL | Connection count; default `8` |
| `DATABASE_BUSY_TIMEOUT_MS` | sqlite | How long one lock wait may take; default `5000` |
| `PG_URL` | PostgreSQL | libpq connection string; required by the PostgreSQL adapter |
| `DATABASE_POOL_TIMEOUT_MS` | PostgreSQL | Checkout wait before `ConnectionTimeout`; default `5000` |
| `DATABASE_IDLE_TIMEOUT_MS` | PostgreSQL | Idle connection lifetime; default `300000` |
| `DATABASE_MAX_LIFETIME_MS` | PostgreSQL | Connection lifetime; default `1800000` |
| `WORKER_CONCURRENCY` | server | Job worker threads; default `1` |
| `PG_CONTAINER_NAME`, `PG_PORT`, `PG_DATABASE` | local development | Overrides for the PostgreSQL dev container |
| `POSTGRES_PASSWORD` | compose | Password shared by `PG_URL` and the database container |
| `PUID`, `PGID` | compose | Container user ids, so the `./storage` mount stays yours |

`SNAILS_ENV` is read on first use. An out-of-vocabulary value makes every predicate false rather than raising, so a typo in the mode doesn't turn into a 500. `Snails.env.development?`, `.test?`, `.staging?`, and `.production?` are the predicates. `Snails.env.name` is the raw name. `Snails.env = "test"` replaces the environment in-process for a test or a manual override.

`snails doctor` prints the settings it can check — the app name, the pin source, the mode, the database target, and whether the signing key is required — before the first boot.

Database connection details are covered in [Concurrency](23-concurrency.md). The app's `Snails.time_zone` setting is covered in [Time, Dates, and JSON](17-time-dates-and-json.md).
