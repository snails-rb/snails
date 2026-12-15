# Local Development

`bin/dev` builds the app and serves it on your machine with the development database. It is the foreground loop: the terminal holds the log, `Ctrl-C` stops the server, and the next run picks up your edits.

## Start it

```text
[snails] pins ok
[snails] core in sync
build manual-demo (up to date)
[snails] serving manual-demo on http://127.0.0.1:3000
[snails] log: tmp/development.log (append)
manual-demo (spinel) listening on http://0.0.0.0:3000, pid 74898
  one green thread per connection; OS workers: main + one per core (SPINEL_WORKERS=N sets the total); processes: 1
```

The first lines check the pin, sync the framework copy, and compile. The next two say where it listens and where the log goes. [Logging](21-logging.md) covers the record format.

The server doesn't watch files. After an edit, stop it and run `bin/dev` again. The rebuild is cached, so only what changed is recompiled. When the build is already fresh and you only want to restart the process, `bin/dev --skip-build` serves the existing binary.

When the app has a worker target (`snails generate worker`), `bin/dev` runs both processes: it builds the server and worker binaries, starts the worker, and serves with the server in producer-only mode (`WORKER_CONCURRENCY=0`), so jobs drain in the worker exactly as in the split deployment. `Ctrl-C` stops both. Without a worker target, the server drains its own queue as before.

`bin/dev --fresh` recreates the development database first. Use it when an experiment has left rows you don't want. It isn't a migration command.

Development-only switches belong in `.env.development` at the app root. `bin/dev` exports it into the server environment when present. It is local state: never commit it, and the test target never reads it (`test/support/test.env` is test-only).

## The database

`snails new` creates `storage/` for a SQLite app. The demo app (`--scaffold`) adds a baseline migration, so run `snails migrate load` before its first boot:

```sh
snails migrate load
```

`bin/dev` never creates, loads, or applies anything. While the database is uninitialized or a migration is pending, it stops before the build and prints the command that fixes it. `--verbose` lists the pending labels and the full repair command.

With the PostgreSQL adapter, `bin/dev` starts a development container named from `APP_NAME` unless `PG_URL` names a database to use directly. `PG_CONTAINER_NAME`, `PG_PORT`, and `PG_DATABASE` override the container settings. [Configuration](16-configuration.md) lists the variables.

## Iterating on the app

The compile is incremental. A change to a controller, model, form, job, or mailer is recompiled on the next run. A new file is added to `gen/` by the generator step before the build. There's no autoload and no file watcher, so a missing `require` is a build error, not a silent runtime miss.

`bin/test` compiles the app and its test cases into one native binary and serves it against a separate, throwaway database. It does not build the binary that `bin/dev` serves, so run `bin/dev` once before using `bin/dev --skip-build`. Use `bin/test` as the check before you call a change complete. `bin/dev` is for seeing the response yourself. [Testing](24-testing.md) covers the harness.

## Running from a checkout

The `bin/` wrappers resolve the CLI without a machine-specific path: `SNAILS_DIR` wins when set, otherwise `snails` on `PATH`. When you are developing the framework itself, point `SNAILS_DIR` at the checkout so the project uses that CLI and its pinned toolchain:

```sh
SNAILS_DIR=/path/to/snails bin/dev
```

Without `SNAILS_DIR`, the wrapper uses the installed release. A project created from a checkout records `SNALS_SOURCE="checkout"` in `pins.toml`, so its framework comes from that working tree. A project created from a release records `"pin"` and syncs the published release. A project can also record `"git"` to fetch its pinned commit from git — no checkout, no published release. [Updating Snails](27-updating-snails.md) covers the pin.

A `"git"` pin names one commit, so your CLI must be at least as new as that commit — see [Getting Started](02-getting-started.md) for the edge build setup. After sync fetches the pin, the wrappers run that commit's CLI, and the generators run with it too, so the code they generate matches the pinned runtime.

[Concurrency](23-concurrency.md) explains the server's green threads, OS workers, and database pool.
