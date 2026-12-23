# Observability

Snails exports three OTLP/HTTP JSON signals: logs, traces, and worker loop metrics. Remote delivery is off until a transport is set. [Logging](21-logging.md) and [Tracing](31-tracing.md) cover their record formats. This chapter covers wiring all three signals to one receiver and the worker loop metrics.

## Wire one receiver

Set the shared receiver in `config/environment.rb`:

```ruby
Snails::Observability.configure(
  endpoint: ENV.fetch("OTLP_ENDPOINT"),
  token: ENV.fetch("OTLP_TOKEN"),
  host_name: "api-1",
  capabilities: %w[posts.published]
)
```

The endpoint is the receiver's base URL. Each transport appends its own path: `v1/logs`, `v1/traces`, and `v1/metrics`. The token goes in the `Authorization: Bearer` header. Keep both values in the environment, never in the committed configuration.

`host_name` sets the `host.name` resource attribute and defaults to `ENV["HOSTNAME"]`. `capabilities` adds an app's domain event names to `snails.protocol.capabilities`. Snails adds its own event and metric names to that list automatically.

The call builds and validates all three transports before assigning any of them, so a bad endpoint or token stops boot with no half-wired signals. Each signal stays off until a transport is set: with no transport, logs stay local, no spans are recorded, and no metrics are sent.

When a signal needs a different receiver or wrapper, set `Snails.logger.transport`, `Snails.tracer.transport`, or `Snails.metrics.transport` directly. [Logging](21-logging.md) and [Tracing](31-tracing.md) cover their direct setup.

## Resource attributes

Every signal's batch records the shared resource attributes. They hold the service name, service version when set, host name when set, deployment environment, process id, Snails version and revision, and the protocol version and capabilities. Each signal adds its own fields on top.

`snails.protocol.capabilities` names the events and metrics the process can emit. A collector can tell an unsupported signal from a failed one.

## Worker loop metrics

A worker process started from the worker target reports its job loops over OTLP `v1/metrics` when a metrics transport is configured. It sends a batch when it starts, then one every 10 seconds. Each metric is a gauge with the labels `snails.role` (`worker`), `snails.loop.kind` (`scheduler` or `worker`), and `snails.loop.index` (the zero-based loop number):

| Metric | Unit | Meaning |
|---|---|---|
| `snails.job.loop.alive` | `1` | `1` while the loop is alive, `0` when it is stopped |
| `snails.job.loop.last_beat.age` | `s` | Seconds since the loop's last beat: a completed pass, a job start, or a job finish |
| `snails.job.loop.busy` | `1` | `1` while the loop is running a job, `0` otherwise |
| `snails.job.loop.active_job.age` | `s` | Seconds since the running job started, sent only while `busy` is `1` |

A long job keeps `busy` at `1` while `active_job.age` grows. `last_beat.age` grows with it because the loop hasn't finished the job or started another pass. A live loop with no job that stops completing passes keeps `busy` at `0` while `last_beat.age` grows.

The reporter logs a failed metrics batch locally and tries again at the next interval. It doesn't stop the worker.

On a stop signal the worker finishes the current job and exits `0`. When a loop stops on a fatal failure, the process exits non-zero. When the worker exits, its metric series stop.

Alert thresholds and missing-series rules belong to the collector or monitoring service. A missing series from a worker that reported before is the liveness signal. These metrics cover the worker target only. A server process with an in-process worker loop doesn't start the reporter.

The worker opens no HTTP port and needs no `/up` health check. These metrics need no database table or migration.

[Background Jobs](15-background-jobs.md) covers the worker target, [Deploying](25-deploying.md) covers splitting it from the server, [Logging](21-logging.md) covers log records, and [Tracing](31-tracing.md) covers spans.
