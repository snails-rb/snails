# Rate Limiting

`ActionDispatch::RateLimit` limits how often a client can reach an action and rejects listed client addresses outright. The dispatcher evaluates the rules before the controller runs; the app declares the rules and can customize the rejection responses (see [Evaluating rules](#evaluating-rules)). [Requests and Parameters](07-requests-and-parameters.md) covers how the client address is calculated behind proxies.

## Throttles

A throttle counts requests in a fixed window. Its block returns the counter key for the request — the string the request counts against — or nil when the rule does not apply. Each distinct key has its own counter:

```ruby
ActionDispatch::RateLimit.throttle("login/ip", limit: 5, period: 60) do |req|
  req.remote_ip if req.post? && req.path == "/login"
end
```

`limit` is the number of requests allowed per window. `period` is the window length in seconds.

## Blocklists

A blocklist rule rejects a request when its block returns a truthy value. It keeps no counter:

```ruby
ActionDispatch::RateLimit.blocklist("maintenance") do |req|
  req.path.start_with?("/admin")
end
```

For blocked addresses and ranges, declare them directly with `blocklist_ip` instead of writing a rule by hand (see [Blocked addresses](#blocked-addresses)).

## Evaluating rules

The dispatcher evaluates the rules for every matched route before the controller runs: blocklists first, then throttles. A blocked request never reaches the throttle counters, and the health route (`/up`) is exempt. On a match, the dispatcher answers through a responder. The defaults are JSON errors — 403 for a blocklist match, and 429 with a `Retry-After` header for a throttle. An app that wants a different default replaces either responder in its boot wiring:

```ruby
# config/environment.rb
ActionDispatch::RateLimit.blocklisted_responder = ->(req) {
  [ 403, { "Content-Type" => "application/json" }, "{\"error\":\"ip_blocked\"}" ]
}
ActionDispatch::RateLimit.throttled_responder = ->(req, retry_after) {
  [ 429, { "Content-Type" => "application/json", "Retry-After" => retry_after.to_s }, "{\"error\":\"rate_limited\"}" ]
}
```

A responder returns `[status, headers, body]`; the throttled responder also receives the retry-after seconds. Evaluation order is fixed: declared blocked ranges first, then blocklist rules, then throttle counters — a blocked request never increments a throttle counter. There is no manual evaluation step for apps to call: declaring the rules and the responders is the whole integration.

## Client identity

Client identity comes from the key the block returns. The common choice is `req.remote_ip`, the client address the dispatcher calculated (see [Requests and Parameters](07-requests-and-parameters.md)). An app behind a proxy whose addresses are outside the trusted ranges trusts them with `ActionDispatch::RemoteIp.trusted_proxies=`; the rate limiter itself reads no vendor headers.

## Blocked addresses

Declare each blocked address or range once at boot:

```ruby
ActionDispatch::RateLimit.blocklist_ip("203.0.113.9")
ActionDispatch::RateLimit.blocklist_ip("198.51.100.0/24")
```

Declarations are recorded in version control with the other rules. Entries are normalized (trimmed, downcased, IPv4-mapped prefix dropped) and validated at declaration, so an invalid address or prefix length raises `ArgumentError` when the app boots. IPv4-mapped IPv6 clients (`::ffff:203.0.113.9`) match IPv4 ranges.

## Windows and storage

Windows align to clock boundaries — the current minute or hour since the epoch — rather than starting at the first request in the window. A burst that straddles a boundary can therefore pass up to twice the limit in a short span. Counters live in `Snails.cache`, which is per-process (see [Caching](18-caching.md)): a restart resets every counter, so the limits assume a single-process deployment.

Global caps across all callers are ordinary throttle rules with a constant key: return the same key for every matching request and let the window count. Every matching rule increments, including on requests another rule rejects. There is no short-circuit between rules.

## Testing

Declarations are process-wide, and the test harness clears the cache between cases. Declare rules once at load and give each case its own client address, as the fixture suite in this repository does.
