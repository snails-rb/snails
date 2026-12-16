# Running Programs

A Snails app runs as a server app or a one-shot app. The difference is what triggers the work, how you check that it worked, and what the app can reach. It is not the language you write.

| Type | Triggered by | Runs as | Database | You check |
|---|---|---|---|---|
| Server app | an HTTP request | a long-running process | yes | the HTTP response |
| Worker target | the app's queue | a long-running process (second binary, same app) | only with the DB queue | the job's log or queue record |
| One-shot app | cron, a timer, CI, or a person at a shell | a short-lived process | no | the exit code |
| Job | the app's queue | inside the server process | only with the DB queue | the job's log or queue record |

A job is not a separate app; it is work inside the app, and [Background Jobs](15-background-jobs.md) covers its contract — including running it in a worker process instead of the server process.

A one-off command an operator runs against the app's own data is not on this list. Work the app schedules itself belongs to jobs. Snails has no command for a one-off operator task. A separate app can't reach the app's data, so keep the command in the app.

## Server app

It's the default. `snails new myapp` creates it. It handles requests, and `bin/dev` serves `GET /up`. Use it when requests drive the work, or when a queue, a scheduler, and the HTTP surface belong in one process. [Deploying](25-deploying.md) covers shipping it.

## One-shot app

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

The project has no database, no routes, and no server. Choose this type when the program has to run where the server stack doesn't go, or when it only needs to run once and report through its exit code. Work that needs the app's models and configuration — a data fix, a seed, a backfill — stays in the app that owns the data.

Define `Snails::Main.oneshot_run` in `config/environment.rb`. The method receives the process arguments and returns the exit code:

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

Return an `Integer` to set the exit code. Any other value means 0. A failure prints one line to stderr and exits 1. `--help` as the only argument prints usage and exits 0.

Put the real work in a plain class under `app/services/` with no framework base class. Keep `oneshot_run` to argument handling and the call.

The binary reads its settings from the environment. Your scheduler supplies them.

Read required settings at the top of `oneshot_run`, so a missing value stops the run before any work starts.

How you schedule it depends on the host. Ubuntu nodes use cron; Arch and other hosts without cron use a systemd timer.

Keep the schedule in the repo: unit files or a crontab file, so the next person sees the schedule the host runs.

### Test a one-shot

Run `bin/test`. It builds the binary and runs your cases against it as a subprocess. A case inherits from `Snails::Harness::OneshotTest`. It runs the binary with `run_oneshot`:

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

`run_oneshot` starts from the test process's environment, merges in `test/support/test.env` (`SNAILS_ENV=test` by default), and applies the per-call `env:` overrides last. If your exporter calls a service, that service is test support code in your app. The harness runs the binary and returns the result; it doesn't stand in for the service. Use the same assertions as other tests: `assert_equal` on the exit status, for example. [Testing](24-testing.md) covers the full set.

### Ship a one-shot

Run `bin/build-binary`. It produces one native binary at `build/<app>`. Copy it to the host and install the same runtime libraries and time zone data a server binary needs. [Deploying](25-deploying.md) covers the list.

Write the environment file to `/etc/<app>.env` with mode `600`, and point your scheduler at the binary. There's no image or compose file for this type.

On a host with systemd, trigger the binary from a timer. Create a system user and check both unit files into your app repository:

```sh
useradd --system --no-create-home host-metrics-producer
```

```ini
# host-metrics-producer.service
[Unit]
Description=Host metrics producer (oneshot)

[Service]
Type=oneshot
EnvironmentFile=/etc/host-metrics-producer.env
User=host-metrics-producer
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

Check the last run's exit status with `systemctl status host-metrics-producer.service` or `journalctl -u host-metrics-producer.service`.

On a host that runs cron, the schedule is one line. Source the environment file, run the binary, and record the exit code:

```sh
* * * * * set -a; . /etc/host-metrics-producer.env; set +a; /usr/local/bin/host-metrics-producer >> /var/log/host-metrics-producer.log 2>&1; echo "exit $?" >> /var/log/host-metrics-producer.log
```

## Choose the type

Ask what triggers the work. An HTTP request handled before the response means a server app. Work the app runs in the background means a job, whether a request or the scheduler enqueues it. Something outside the app — cron, a timer, CI, a person at a shell — means a one-shot app, unless the work needs the app's data. The types differ in what starts them and what they can reach: a one-shot app has no database or models, so data work stays in the server app.
