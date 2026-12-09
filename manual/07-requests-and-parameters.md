# Requests and Parameters

A controller reads one request object and one params object. The params are built from the request body, the query string, and the route's path captures, in that order. A query value wins over a body field with the same name, and a path capture wins over both.

## How params are built

JSON, urlencoded, and multipart bodies all reach the controller as the same String-keyed `ActionController::Parameters` (a Hash subclass). A body counts as JSON when its media type is `application/json` or ends with `+json` (`application/vnd.api+json`). A JSON body keeps its scalar types; form, query, and path values are Strings. Nested fields keep their structure:

```ruby
# POST /posts/42/comments?page=2, body: {"comment": {"body": "hello"}}
params["page"]          # => "2"        from the query string
params["comment"]       # => {"body" => "hello"}
params["comment"]["body"] # => "hello"
params["post_id"]       # => "42"       from the route
```

A JSON object keeps its nesting, so `{"user": {"name": "Sue"}}` and a urlencoded `user[name]=Sue` build the same tree. A JSON array keeps every element, the same way a urlencoded `tags[]=red&tags[]=blue` does. JSON scalar values keep the type the client sent: a JSON number becomes an Integer or a Float, a boolean stays `true` or `false`, and `null` stays `nil`. Form, query, and path values are Strings.

```ruby
# POST /queries?limit=10, body: {"limit":5,"ratio":0.5,"dry":false,"note":null}
params["limit"]   # => "10"   from the query string
params["ratio"]   # => 0.5    from the JSON body
params["dry"]     # => false
params["note"]    # => nil
```

Read an array directly, or filter the keys of its objects with `params.permit`. When a query value shares a name with a JSON body field, the query value wins in `params`; the value from the body stays in `request.request_parameters`.

To read only the body, use `request.request_parameters`. It holds the body's fields and nothing else; the query string and the path captures are not merged in. A JSON body keeps its arrays, nested objects, and scalar types there too; a form body keeps its text fields as Strings. Inside a controller, `params` and `request.params` are the same Parameters object.

Request params are mutable and String-keyed. `params[:id]` is always `nil`. Read `params["id"]`. `params.require` accepts a Symbol or a String key. `params.permit` and `params.expect` take Symbols for their filters, because the filters are code, not request data; the result keys stay Strings, and the values keep the type the request carried.

Path captures arrive as Strings. The generated model declares its integer columns, so the model casts the value when it builds the condition:

```ruby
@post = Post.find(params["id"])
```

A non-decimal value such as `"1-welcome"` raises `Sqlx::CastError`, which the framework turns into `400 Bad Request`. A TEXT or UUID primary key isn't declared as an integer column, so it stays an exact string lookup.

A route constraint checks the captured format during routing. A segment that does not match the constraint matches no route, so the framework returns `404 Not Found` and the action never runs. The capture is still a String; the constraint changes routing, not the value type.

A route can carry a format extension. `GET /posts.json` matches the `/posts` route and sets `params["format"]` to `"json"`. The extension isn't part of the path captures.

## Read the request

The request object exposes the methods a controller usually reads:

```ruby
request.request_method   # "GET"
request.path             # "/posts/42"
request.fullpath         # "/posts/42?page=2"
request.host             # "example.com"
request.url              # "https://example.com/posts/42?page=2"
request.protocol         # "https://"
request.remote_ip        # "203.0.113.7"
request.user_agent
request.referer
request.get?             # true for GET
request.head?            # true for HEAD
request.xhr?             # true when X-Requested-With is XMLHttpRequest
request.ssl?             # true behind a TLS terminator that sets X-Forwarded-Proto
request.content_type     # "application/json; charset=utf-8", or nil when absent
request.media_type       # "application/json", without parameters
request.content_length   # bytes, 0 when the request has no body
request.json?            # true for application/json and +json media types
```

Headers are a read-only, case-insensitive view. Both the header name and the internal env key are accepted:

```ruby
request.headers["Authorization"]       # "Bearer …"
request.headers["HTTP_AUTHORIZATION"]  # same value
request.headers.fetch("X-Request-Id", "none")
request.headers.to_h                   # all headers, lowercase names
request.headers.each_header { |name, value| ... }
```

The raw body is an IO, because a parser may need to read it more than once:

```ruby
request.body.rewind
request.body.read        # the whole body
request.raw_post         # the same text without touching the cursor
```

The parser has already consumed the body into `params` and `request.request_parameters`. Use those views instead of parsing `raw_post` again. `request.raw_post` returns the bytes without moving the cursor, for forwarding the body or for a parser the framework doesn't provide.

### The client IP behind a proxy

`request.remote_ip` is the client address, not the socket peer. When a proxy sets `X-Forwarded-For`, the dispatcher walks the list from the nearest proxy outward and stops at the first address that isn't a trusted proxy. Addresses further left may be client-supplied, so they don't win.

When `X-Forwarded-For` carries no usable address, the dispatcher reads the standard `Forwarded` header (RFC 7239) instead and walks its `for=` values the same way. When `X-Forwarded-For` carries an address, the dispatcher doesn't consult `Forwarded`, so the two headers never conflict.

The default trusted ranges are the loopback, private, and link-local blocks, for IPv4 and IPv6. A proxy outside those blocks needs an explicit entry in `config/environment.rb`:

```ruby
ActionDispatch::RemoteIp.trusted_proxies = ["10.0.0.0/8", "203.0.113.0/24"]
```

The assignment replaces the whole list, defaults included. An invalid entry raises `ArgumentError` when the app boots.

The walk trusts the chain from the first untrusted hop outward, so it assumes a proxy at the edge sets or appends the header. If clients can reach the app directly, strip `X-Forwarded-For` at the edge first — a direct client can spoof its address otherwise. The `Forwarded` fallback carries the same assumption: the edge proxy sets or appends it, or strips a client-supplied one.

### Rate limiting

`ActionDispatch::RateLimit` limits requests per client address and rejects blocked addresses. Apps declare throttle and blocklist rules at boot, evaluate them before the action runs, and render rejections themselves. [Rate Limiting](32-rate-limiting.md) covers the rules, evaluation order, blocked ranges, and window behavior.

## Cookies

The request's parsed cookies are a String-keyed hash on `request.cookies`:

```ruby
request.cookies["session"]       # the value, or nil when the cookie is absent
```

The controller's `cookies` jar reads the same values and records writes:

```ruby
cookies[:session]                  # the value, or "" when absent
cookies[:session] = "abc123"       # Set-Cookie: session=abc123; Path=/; SameSite=Lax
cookies[:session] = {
  value: "abc123",
  httponly: true,
  secure: true,
  same_site: :strict,
  path: "/",
  max_age: 3600
}
cookies.delete(:session, path: "/")
```

A write records a `Set-Cookie` line. Several writes in one request produce several lines. The defaults are `path: "/"` and `same_site: :lax`. `secure` and `httponly` stay false until you set them. A nil value deletes the cookie.

Options are `expires:` (a `Time`), `max_age:` (seconds), `path:`, `domain:`, `secure:`, `httponly:`, and `same_site:` (`:lax`, `:strict`, `:none`, or `nil`). An unknown key raises `ArgumentError`. An invalid name, path, or domain raises `ArgumentError` too. A name must be an RFC 6265 token: visible ASCII without separators. A path or domain must be header-safe; a `;`, a control byte, or CR/LF raises. `same_site: :none` needs `secure: true`. A `__Host-` name needs `secure: true`, `path: "/"`, and no `domain:`. A `__Secure-` name needs `secure: true`.

`cookies[:missing]` returns `""`, not `nil`. Read `request.cookies` when you need to tell an absent cookie from an empty value. `cookies.permanent[:name] = "value"` adds a 20-year expiry.

`cookies.to_h` returns the inbound cookies with this request's pending writes. `cookies.each` walks that snapshot. The `permanent` and `signed` wrappers read and write individual keys; they do not provide a whole-jar read.

`cookies.signed[:name]` signs the value with a cookie-specific key derived from `SECRET_KEY_BASE` and verifies it on read. A tampered value, or a value signed for another cookie name, reads `nil`:

```ruby
cookies.signed[:token] = {
  value: "abc",
  httponly: true,
  secure: true,
  same_site: :strict
}
cookies.signed[:token]             # "abc", or nil when the signature does not verify
cookies.signed.permanent[:token] = "abc"
```

`cookies.signed` accepts the same options Hash as the plain jar. Signing prevents tampering, not reading: the value is Base64-encoded, not encrypted. Signing does not expire a token; the cookie's `max_age` or `expires` controls browser retention, and the app checks its own timestamp when it needs a validity window.

The jar is the supported write path. Do not set `Set-Cookie` through `response.headers`. That hash holds one value per header and cannot hold several cookies.

The framework does not provide sessions. If you need sessions, implement them in your app.

## Narrow input before it reaches a model

`params` carries the strong-parameters reads. Call them in the controller, where a bad request is cheap to reject:

```ruby
name = params.require(:name)
message = params.expect(:message)
```

`require` raises `ActionController::ParameterMissing` when the key is absent or its value is `nil`, a blank String, or an empty Hash/Array. `false` is a value and comes back as `false`. The framework turns the exception into a 400 with `{"error":"bad_request"}`, so a missing field never reaches the model as `nil`. For a nested resource, `params.require(:user)` returns the nested Parameters.

`expect` reads one scalar value. It requires the key, applies the scalar filter, and refuses a nested Hash or Array with the same 400. That is the check a hand-written `is_a?` used to make:

```ruby
message = params.expect(:message)   # the request's value, or 400
```

A JSON body keeps its JSON scalar types; a form body's values are Strings. A file part is an upload, not a scalar; read it as an upload.

When an input has several fields, declare a form and mark each field with `attribute`. The controller passes `params` to `new` and calls `valid?`; the form checks the declared types and runs its rules, so the action does not repeat those checks. A JSON body and a form body use the same `Form.new(params)` call. When the body must be validated without a query value overriding it, pass `request.request_parameters` instead. [Forms and Validation](13-forms.md) shows how to declare the fields and rules, and [Error Handling](20-error-handling.md) lists the status to return for each input error.

`permit` keeps a declared subset and drops everything else:

```ruby
permitted = params.permit(:title, :body, { author: [ :name, :email ] }, { tags: [] })
permitted["title"]   # => "…"
permitted[:title]    # => nil
```

The result is another `Parameters` object with String keys at every level. A Symbol filter keeps a scalar value of any type except a nested Hash or Array: `nil`, `false`, and numbers stay. `{}` keeps a nested Hash as-is. An array of Symbols keeps only those keys of a nested Hash, and maps each Hash element of an array through the same list. Unknown fields don't raise — they are dropped, which is the point of a permit list. Filter names are Symbols because they are code; result keys are Strings because they are request data.

`require`, `permit`, and `expect` are the strong-parameters surface. Read a field directly with `params["field"]` when its type is already clear; use a form when several fields need type checks and validations.

## Uploads

A `multipart/form-data` body puts text parts in `params` and file parts under the same nested key, as `ActionDispatch::Http::UploadedFile`:

```ruby
file = params["avatar"]                  # the uploaded file
file.original_filename                   # "portrait.jpg"
file.content_type                        # "image/jpeg"
file.size                                # bytes
file.read                                # the bytes, in memory
```

An empty file input is dropped, so `params["avatar"]` is `nil`. Uploaded bytes stay in memory until your storage code writes them. There's no disk-backed upload path. A body over 8 MiB is refused before it is read with a 413. A body that hasn't finished arriving after 30 seconds gets a 408, and a body that ends early or doesn't parse is a 400.

## Limits

The request parser enforces its limits before the action runs:

| Limit | Value | Response |
|---|---:|---|
| Request body | 8 MiB | 413 |
| Whole-body read | 30 seconds | 408 |
| Nesting depth | 100 levels | 400 |
| Malformed %-escape, invalid UTF-8, mixed array/hash name | — | 400 |

A JSON body that isn't an object, or that doesn't parse, is also a 400. Those responses are JSON, like every other route response.

When a job or another caller needs the current request outside a controller instance, `ActionController::Current.request` and `.controller` hold it for the duration of the action.

Authentication reads the same `Authorization` header. [Authentication](08-authentication.md) covers that path.
