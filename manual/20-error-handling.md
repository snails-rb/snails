# Error Handling

A missing record is a 404, a malformed request is a 400, and an unhandled exception is a 500. The framework provides those defaults so a controller doesn't repeat them. The app decides when a different response — a JSON error document, a conflict status, a redirect — is the better choice.

## Default responses

| Failure | Status | Body |
|---|---:|---|
| No route matches | 404 | `{"error":"not_found"}` |
| Body or query doesn't parse | 400 | `{"error":"bad_request"}` |
| Required parameter missing | 400 | `{"error":"bad_request"}` |
| `Sqlx::RecordNotFound` escapes the action | 404 | `{"error":"not_found"}` |
| Any other exception | 500 | `internal server error` (plain text) |

The last row is the server's last resort, not a JSON error. A 500 doesn't include the exception message in the response. The exception and the request go to the log as `request.failed`.

A response whose status is 500 or higher is also recorded as `request.failed`, even when the action returned it instead of raising. A 4xx response is a completed request.

## Input validation status

The framework turns a `ParameterMissing` into a 400, and a body that does not parse gets the 400 in the default table above. When a form rejects a value, the controller chooses the status, because only the action knows which values it expects from the query string and which from the body. `Snails::Form` never raises on invalid input. It exposes `valid?` and `errors`, and the controller renders the response.

| Input | Status | Decided by |
|---|---:|---|
| Required or blank parameter | 400 | framework (`ParameterMissing`) |
| A scalar key whose value is a Hash or Array (`params.expect`) | 400 | framework (`ParameterMissing`) |
| A query form fails its type check or a validation | 400 | controller |
| A body form fails its type check or a validation | 422 | controller |

The query string is part of the URL, so an invalid value makes the request malformed (400). The server received and understood the body; 422 says its content is not acceptable. The controller renders that status in the action, and the error body is the app's choice. [Forms and Validation](13-forms.md) shows how to declare the form.

## Handle a missing record once

The base controller in the demo app (`--scaffold`) customizes the default 404 for every action and filter in one place:

```ruby
class ApplicationController < ActionController::API
  def process_action(action_name)
    super
  rescue Sqlx::RecordNotFound
    head(:not_found, content_type: "application/json; charset=utf-8")
  end
end
```

`Post.find` and `Post.find_by!` raise. `process_action` runs every action, so one rescue covers them all. `head` sends the status and headers without a body. `super` is required: it runs the filter chain and the action. An override that replaces the dispatch must call `send_action(action_name)` instead so the action still gets its implicit 204.

Rescue a second class the same way when the app has a better response for it:

```ruby
def process_action(action_name)
  super
rescue Sqlx::RecordNotFound
  render(json: { "error" => "not_found" }, status: :not_found)
rescue Sqlx::RecordNotUnique
  render(json: { "error" => "conflict" }, status: :conflict)
end
```

For a case that belongs to one action, use a normal `begin`/`rescue` in that action. Don't rescue `Exception`. The framework re-raises `SystemExit`, `SignalException`, and `NoMemoryError` at its own boundaries, and catching them in app code only hides the failure.

## The error classes

| Class | Raised when |
|---|---|
| `Sqlx::RecordNotFound` | `find`, `find_by!`, or an app `raise` names a missing row |
| `Sqlx::RecordNotUnique` | an INSERT or UPDATE trips a unique index |
| `Sqlx::Busy` | a database lock wait exceeds the adapter's budget |
| `Sqlx::ConnectionTimeout` | a connection checkout waits past the pool budget |
| `Sqlx::ConnectionFailed` | the database session is gone |
| `ActionController::ParameterMissing` | `params.require` or `params.expect` refuses a missing, blank, or non-scalar value |
| `Sqlx::RecordInvalid` | app code constructs it for a failed record |
| `Sqlx::ValueTooLong` | app code constructs it for an over-long value |

`RecordInvalid` and `ValueTooLong` are never raised by the framework. They exist so an app can use one error vocabulary and one rescue list. Constructing them is the app's choice.

`Sqlx::Busy` means the unit didn't commit, so retry the whole transaction or job. `Sqlx::ConnectionFailed` may leave the unit's outcome unknown — the statement may have committed — so retry the whole unit, never one statement inside it. `ConnectionTimeout` means the statement didn't run, so the same retry rule applies.

There's no `rescue_from`. Registration is a plain method override, which keeps the request path readable and makes the order of rescues explicit. `ActionController::UnpermittedParameters` and `ActionController::UnknownFormat` exist for rescue clauses but nothing in the framework raises them.

## Failures in the background

A job that raises is recorded by the job stack and doesn't stop the worker loop. The DB-backed queue writes the exception class and message to the queue row. Job bodies aren't retried. A row the running binary can't execute is a delivery failure: the job name has no class in this binary, or its payload isn't valid JSON. The queue returns it to pending with a growing delay and turns it into a dead letter after the attempt limit. A periodic callback that raises becomes a `scheduler.callback_failed` record and doesn't stop the other callbacks. [Background Jobs](15-background-jobs.md) covers the queue lifecycle.

A failed request keeps its server log. `bin/test` names the kept log path on a failed load. `bin/dev` streams to `tmp/development.log` and appends. `snails doctor` checks the setup before you go looking for an exception.

[Logging](21-logging.md) covers the record fields a failure leaves behind.
