# Running Programs

A Snails program runs in one of three ways. The difference is who starts it and how you check that it worked — not what the code does.

| Type | Started by | Ships as | Database | You check |
|---|---|---|---|---|
| Server app | an HTTP request | a long-running binary | yes | the HTTP response |
| Oneshot | cron, a timer, or CI | a short-lived binary | optional | the exit code |
| Job | the app's queue | inside the server process | yes | the queue row |

A job is not a fourth type. It is work the server already owns, and [Background Jobs](15-background-jobs.md) covers its contract.

An in-app task is not on this list. It is a one-off command an operator runs against the app's own data. Scheduled work belongs to jobs. There is no entry point for the one-off case yet. Do not build a separate app for it.

## Server app

This is the default. `snails new myapp` creates it. `bin/dev` serves `GET /up`. Use it when requests drive the work, or when a queue, a scheduler, and the HTTP surface belong in one process. [Deploying](25-deploying.md) covers shipping it.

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

The project has no database, no routes, and no server. Build a separate binary when it has to run somewhere the server stack does not go. Build it when all it needs to do is run once and report back through its exit code. Work that needs the app's models and configuration — a data fix, a seed, a backfill — stays in the app that owns the data.

Define the work as `Snails::Main.oneshot_run` in `config/environment.rb`. The method receives the process arguments and returns the exit code:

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

Return an `Integer` to set the exit code. Any other value means 0. A failure prints one line to stderr and exits 1. `--help` as the only argument prints usage and exits 0. Put the real work in `app/services/`, a plain class with no framework base class. Keep `oneshot_run` to argument handling and the call.

The binary reads its settings from the environment. Your scheduler supplies them. A missing required value stops the run at entry, before any work happens. How you schedule it depends on the host. Ubuntu hosts use cron. Hosts without cron use a systemd timer. Check the unit files into the app repository. The next person who opens the project sees the same scheduling the host runs.

### Test a oneshot

`bin/test` builds the binary and runs your cases against it as a subprocess. A case inherits from `Snails::Harness::OneshotTest`. It runs the binary with `run_oneshot`:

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

`run_oneshot` starts from the test process's environment, merges in `test/support/test.env` (`SNAILS_ENV=test` by default), and applies the per-call `env:` overrides last. If your exporter pushes to a service, the receiving end is test support code in your app. The harness runs the binary and hands you the result; it does not impersonate the service. Assertions are the shared ones — `assert_equal` on the exit status, for example. [Testing](24-testing.md) covers the full set.

### Ship a oneshot

`bin/build-binary` produces one native binary. Copy it to the host, write its environment file beside it (mode `600`), and point your scheduler at it. There is no image and no compose file for this type. [Deploying](25-deploying.md) covers the server image recipes.

On a host with systemd, trigger the binary from a timer. Check both unit files into your app repository:

```ini
# host-metrics-producer.service
[Unit]
Description=Host metrics producer (oneshot)

[Service]
Type=oneshot
ExecStart=/usr/local/bin/host-metrics-producer
```

```ini
# host-metrics-producer.timer
[Unit]
Description=Run host-metrics-producer every minute

[Timer]
OnCalendar=minutely
Persistent=true

[Install]
WantedBy=timers.target
```

Install them under `/etc/systemd/system/` and enable the timer:

```sh
systemctl daemon-reload
systemctl enable --now host-metrics-producer.timer
```

Cron is the same shape on Ubuntu hosts: a `* * * * *` entry pointing at the binary.

## Which type

Ask who starts the program. A request means a server app. The app's own scheduler means a job. Anything else — cron, a timer, a person at a shell on a host without the server — means a oneshot, unless the work needs the app's data. If it does, keep the work in the app. The types differ in deployment, not in what the code may touch.
