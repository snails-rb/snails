# Tracing

A trace follows one request or job through its spans — one timed operation each, such as the request itself, a database read, the job it enqueues, and the job run. Snails creates these spans automatically and exports them as OpenTelemetry Protocol (OTLP) over HTTP JSON when a trace transport is configured. Tracing is off by default, so the request and job paths stay unchanged until the app opts in.

## Turn it on

Set the transport in `config/environment.rb`:

```ruby
Snails.tracer.transport = Snails::Tracer::OTLPTransport.new(
  endpoint: ENV.fetch("OTLP_ENDPOINT"),
  token: ENV.fetch("OTLP_TOKEN")
)
```

The endpoint is the collector's base URL. The transport appends `v1/traces` to it. The token goes in the `Authorization: Bearer` header. Both values belong in the environment, never in the committed configuration.

To wire traces with logs and worker metrics to one receiver in one call, use `Snails::Observability.configure`. [Observability](33-observability.md) covers the shared setup and worker metrics.

Without a transport, Snails creates no spans and keeps no trace data. A configured transport turns on automatic request, database, and job spans. If span delivery fails, Snails writes a local log line; the request or job that produced the spans still succeeds.

## Spans Snails creates

| Boundary | Span name | Kind | Notable attributes |
|---|---|---|---|
| Request | `GET /posts/:id` | `server` | `http.request.method`, `url.path`, `http.route`, `http.response.status_code`, `snails.request_id` |
| Database | `SELECT posts` | `client` | `db.system.name`, `db.query.summary` |
| Job enqueue | `SendEmailJob publish` | `producer` | `messaging.destination.name`, `messaging.operation`, `snails.job.name` |
| Job run | `SendEmailJob process` | `consumer` | `messaging.destination.name`, `messaging.operation`, `snails.job.name`, `snails.job.id`, `snails.job.attempt` |

A request span opens after CORS handling, before any database work. Its name starts as the HTTP method and becomes the route pattern when a route matches. A valid inbound `traceparent` header (the W3C trace context) continues the caller's trace. A malformed header is ignored and the request starts a new trace.

A database span wraps each query and write. A cached read also creates a span and records `snails.db.cache_hit` as `true`. The span name and summary contain the operation and table names, not SQL values. When the operation cannot be recognized, the span name falls back to the database system name. A raw SQL statement does not set `db.operation.name` or `db.collection.name`, because one statement can carry multiple operations and tables; `db.query.summary` keeps them in order. Parameterized SQL text is opt-in with `Snails.tracer.db_query_text = true`; raw SQL text is never included.

A job enqueue opens a producer span. The job body opens a consumer span in the worker that runs it. Snails creates no spans for its own trace-delivery and log-delivery jobs, so delivery does not trace itself.

A request span ends with status `ok` for 2xx and 3xx responses, `unset` for 4xx, and `error` for 5xx or an exception. An exception is recorded as an `exception` event.

## Connect job runs

By default, a job run starts a new trace and links it to the enqueue span. A long wait or retry therefore does not extend the request trace, while the link records the enqueue relationship. Set the other mode when the app wants the run to continue the same trace:

```ruby
Snails.tracer.job_trace_mode = :child
```

The database queue stores the enqueue trace context in `snails_queue_jobs.metadata`, a nullable JSON column separate from the job payload. The keys are `traceparent` and, optionally, `tracestate`. The process queue keeps the same metadata in its in-memory entry.

A job without metadata, or with malformed metadata, starts a new trace. Trace metadata never causes a job failure.

## Add an app span

Wrap app work in `Snails.tracer.in_span`:

```ruby
Snails.tracer.in_span("checkout.charge", attributes: { "cart.items" => 3 }) do |span|
  result = charge_cart
  span.set_attribute("charge.provider", "stripe")
  span.add_event("charge.approved")
  result
end
```

When tracing is off or the trace is not sampled, the block receives a no-op span. The span is never nil, so the block does not need to check for one; it returns its own value.

Span names must be low-cardinality — a small fixed set such as `checkout.charge`, not one name per user or id. Values belong in attributes: strings, integers, floats, and booleans. `set_status(:error, message: "card declined")` records a failure. The span closes automatically, including when the block raises.

## Work with logs

A log written inside a span records the same trace and span ids. The local line adds `trace_id=` and `span_id=` next to `request_id=`:

```text
request_id=bfac7f3e trace_id=0af7651916cd43dd8448eb211c80319c span_id=b7ad6b7169203331 hello
```

The OTLP log record carries `traceId`, `spanId`, and `flags` at its top level, not in attributes. When no span is active, the trace fields are omitted. The request record still has its request id.

A job's `job.finished` and `job.failed` records are written after the run span closes, so they do not carry trace fields. Logs written inside the job body do.

[Logging](21-logging.md) covers the local line and the OTLP log records.

## Sampling and settings

The sampler decides at the start of a new trace, using the trace id. Child spans follow the root span's decision. The defaults and settings are:

| Setting | Default | Meaning |
|---|---|---|
| `Snails.tracer.transport` | `nil` | No spans until a transport is set |
| `Snails.tracer.sample_rate` | `1.0` in development and test, `0.1` elsewhere | Share of new traces to record. `0.0` records no new trace |
| `Snails.tracer.db_query_text` | `false` | Include parameterized SQL text in database spans |
| `Snails.tracer.job_trace_mode` | `:link` | Link a job run to the enqueue span, or use `:child` for the same trace |
| `Snails.tracer.trace_policy` | `nil` | The collection policy. `nil` delivers every span |

`Snails.tracer.sample_rate` accepts a number from `0.0` to `1.0`. If the inbound `traceparent` marks the trace as sampled, the request continues it.

Set these values in `config/environment.rb`. [Configuration](16-configuration.md) covers the file.

## Choose what to collect

Set `Snails.tracer.trace_policy` to a `Snails::Tracer::TracePolicy` subclass. The policy makes two decisions: keep this span, and keep this trace.

```ruby
class HealthCheckPolicy < Snails::Tracer::TracePolicy
  def keep_trace?(trace)
    trace.root.nil? || trace.root.attributes["http.route"] != "/up"
  end
end

Snails.tracer.trace_policy = HealthCheckPolicy.new
```

`keep_span?` drops one finished span. `keep_trace?` receives the spans of one trace in the current batch and drops the rest together. `trace.root` is the parentless span, or `nil` when the batch holds only children; `trace.spans` returns a copy and `trace.each_span` yields each span. The base class keeps every span and trace, so a policy implements only the decision it needs.

The policy is not a sampler. `sample_rate` decides whether a new trace is recorded; the policy decides what leaves the process after the spans exist. It is also not tail sampling: a span already delivered in an earlier batch cannot be recalled. The collector owns exact trace-level filtering.

If a predicate raises or returns something other than `true` or `false`, Snails writes a local warning and delivers the batch unfiltered. The policy runs in request and flush threads, so it must be thread-safe and cheap.

## Outbound HTTP

Snails does not create client spans for outbound HTTP. Wrap the call in a client span and add the trace headers to the request:

```ruby
Snails.tracer.in_span("query_agent.request", kind: :client) do |span|
  headers = { "Authorization" => "Bearer " + token }
  headers.merge!(Snails.tracer.trace_headers)

  request = Net::HTTP::Post.new(uri, headers)
  request.body = body

  response = Net::HTTP.start(uri.host, uri.port, use_ssl: uri.scheme == "https") do |http|
    http.request(request)
  end

  span.set_attribute("http.response.status_code", response.code.to_i)
  span.set_status(response.code.to_i >= 400 ? :error : :unset)
  response
end
```

`Snails.tracer.trace_headers` returns the W3C `traceparent` header and, when the incoming trace carried one, `tracestate`. It returns an empty Hash when tracing is off or no trace is active, so merging is always safe. Call it inside the client span so the downstream server span is that client span's child. A trace that is not recorded still propagates with `sampled=0`, so the downstream keeps the trace id.

`Snails.tracer.traceparent` remains available when a caller needs only the header value.

## What leaves the process

After the trace policy runs, the transport receives span batches. Each span has resource attributes for the service, host, process, environment, and Snails version. Span attributes contain request metadata, SQL summaries, and messaging metadata. Database values, query strings, request bodies, and response bodies are not included by default.

Snails does not store traces. The collector handles storage, retention, and the trace UI. [Deploying](25-deploying.md) covers the container environment and the `GET /up` health check.

## Trail, a running example

Trail is a demo app built on Snails. It points the OTLP transport at its own ingest endpoint and stores one row per span in SQLite. Its [tracer setup](https://github.com/snails-rb/trail-demo/blob/main/config/environment.rb) also sets a trace policy and turns on parameterized SQL text in database spans. Its [trace ingest](https://github.com/snails-rb/trail-demo/blob/main/app/controllers/ingest/traces_controller.rb) stores the spans the transport sends. The UI shows the trace behind each chat response as a [waterfall](https://github.com/snails-rb/trail-demo/blob/main/web/src/traces/TraceWaterfall.tsx). The [live demo](https://trail-demo.snails-rb.org) runs the same app.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="https://raw.githubusercontent.com/snails-rb/snails/main/assets/demo/trail-logs-dark.webp">
  <img alt="Trail logs beside a chat response showing its SQL and trace card" src="https://raw.githubusercontent.com/snails-rb/snails/main/assets/demo/trail-logs-light.webp">
</picture>

## Limits

- The `job.finished` and `job.failed` records are outside the run span and have no trace fields.
- Outbound HTTP has no automatic client span. The app wraps the call in a client span and merges `Snails.tracer.trace_headers` into the request headers.
- Snails does not create spans for CORS preflight, process start, or scheduler callbacks.
- Span attribute values are scalar. Arrays and nested values are not supported.
- The trace policy is per batch. A trace whose root is not in the batch cannot be dropped as a whole.

[Background Jobs](15-background-jobs.md) covers job execution and the database queue. [Logging](21-logging.md) covers records and log delivery.
