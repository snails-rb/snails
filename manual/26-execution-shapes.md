# Execution Shapes

A Snails program takes one of three shapes. Pick by who wakes it and how you observe the result, not by what the work does.

| Shape | Woken by | Ships as | Database | You observe |
|---|---|---|---|---|
| Server app | a request | a long-running binary | yes | an HTTP response |
| Oneshot | cron, a timer, CI | a short-lived binary | optional | the exit code |
| Job | the app's queue | inside the server process | yes | a queue row |

A job is not a fourth shape: it is work the server already owns. [Background Jobs](15-background-jobs.md) covers its contract.

An in-app task — a one-off command an operator runs against the app's own data — is not a shape here. Jobs cover scheduled work; the operator case has no entry point yet, so do not build a separate app for it.

## Server app

The default. `snails new myapp` creates it, and `bin/dev` serves `GET /up`. Reach for it when requests drive the work, or when a queue, a scheduler, and the HTTP surface belong in one process. [Deploying](25-deploying.md) covers shipping it.

## Oneshot app

Create one with a flag:

```sh
snails new exporter --oneshot
```

```text
[snails] created exporter (oneshot app)
  cd exporter
  bin/dev          run the oneshot once
  bin/test         run the test suite
  bin/build-binary build the oneshot binary
```

The project has no database, no routes, and no server. A separate binary earns its place when the deploy surface differs from the server's. It runs on a host with no server stack, or it only needs to run once and report through its exit code. Work that needs the app's models and configuration (a data fix, a seed, a backfill) does not belong here. That work belongs in the app that owns the data.

Define the work as `Snails::Main.oneshot_run` in `config/environment.rb`. It receives the process arguments and returns the exit code:

```ruby
# config/environment.rb
module Snails
  module Main
    def self.oneshot_run(args)
      Exporter.new.run
    end
  end
end
```

An `Integer` return value becomes the exit code; any other value means 0. A failure prints one line to stderr and exits 1. `--help` as the only argument prints usage and exits 0. Put the real work in `app/services/` — a plain class with no framework base class — and keep `oneshot_run` to argument handling and the call.

The binary's settings come from the environment your scheduler provides. Required values fail at `oneshot_run` entry, before any work runs. The scheduler differs by host: cron on Ubuntu, a systemd timer where cron is absent. Check the unit files into the app repository, so a later session sees the same scheduling the host runs.

### Test a oneshot

`bin/test` builds the binary and runs cases against it as a subprocess. A case inherits from `Snails::Harness::OneshotTest` and drives the binary with `run_oneshot`:

```ruby
require_relative "support/test_helper"

if Snails::Harness.file_selected?
  class ExporterSmokeTest < Snails::Harness::OneshotTest
    test "exporter exits 0" do
      result = run_oneshot
      assert_equal(0, result.exit_status)
    end
  end
end
```

`run_oneshot` merges the inherited environment with `test/support/test.env` (`SNAILS_ENV=test` by default) and the per-call `env:` overrides. The other end of the wire — a receiver your exporter pushes to — is test support code in your app, not part of the harness. Assertions are the shared ones (`assert_equal` on the exit status, for example). [Testing](24-testing.md) covers the shared vocabulary.

### Ship a oneshot

`bin/build-binary` produces one native binary. Copy it to the host, write its environment file beside it (mode `600`), and point your scheduler at it. There is no image and no compose file for this shape. [Deploying](25-deploying.md) covers the server image recipes.

## Which shape

Ask who wakes the program. A request means a server app. The app's own scheduler means a job. Anything else — cron, a timer, a human at a shell on a host without the server — means a oneshot, provided the work does not need the app's data. If it does need the data, keep the work in the app: the shapes differ in deployment, not in what the code may touch.
