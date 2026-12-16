# Routes and Controllers

You declare routes in `config/routes.rb` and point them at controllers that subclass `ActionController::API`. A controller reads the request and renders a response — JSON, a redirect, a header-only status, or bytes.

## Declare routes

The route table is a sequence of route declarations collected in order. The demo app that `--scaffold` adds declares its routes like this:

```ruby
module Snails
  module RouteTable
    def self.table
      collect do
        get "/up", Snails::HealthController, :show
        resources "/posts", Api::PostsController, format: :json
        resources "/posts/:post_id/comments", Api::CommentsController, format: :json
      end
    end
  end
end
```

`resources` expands to five entries — `GET` and `POST` on the collection, `GET`, `PUT`, and `DELETE` on the member. A nested path such as `/posts/:post_id/comments` scopes the child to its parent.

> [!WARNING]
> Declaring the table as an array literal is deprecated and will be removed in 1.8.0. Use the collect block form above.

When two hand-written `get` entries derive the same path helper name (`/posts` and `/posts/:id` both want `posts`), give one an `as:` name:

```ruby
get "/posts", Api::PostsController, :index
get "/posts/:id", Api::PostsController, :show, as: :post
```

`resources` takes a `format:` keyword and an `only:` subset. The subset is an Array:

```ruby
resources("/devices", Api::DevicesController, format: :json, only: [:create, :show])
# GET /devices, POST /devices, GET /devices/:id
```

`resources` also takes a `constraints:` keyword; [Path constraints](#path-constraints) covers it.

An action outside `:index`, `:create`, `:show`, `:update`, and `:destroy` is refused when the route table is built, so a typo can't silently remove a route. The `format:` keyword forces the request format for every entry. The common `:json` value matches the API default.

> [!WARNING]
> The positional forms of these two arguments are deprecated and will be removed in 1.8.0.

A route matches the GET entry for a HEAD request too. The action sees `request.head?` and the server sends the status and headers without the body. A known extension on the last path segment — `/posts.json` — matches the `/posts` entry and sets `params["format"]`.

### Singular resource

A singular resource exists once per client — a profile, a current session, a cart. `resource` expands to four entries on one path, with no `:id`:

```ruby
resource("/profile", Api::ProfileController, format: :json)
# GET /profile, POST /profile, PUT /profile, DELETE /profile
```

The actions are `:show`, `:create`, `:update`, and `:destroy`. There is no `:index` because there is only one, and no `:new` or `:edit` because the framework is API-only. The `only:` keyword filters the actions, like `resources`:

```ruby
resource("/v1/session", Api::SessionsController, format: :json, only: [:show, :create, :destroy])
```

An action outside those four is refused when the route table is built, so a typo can't silently remove a route. A nested path keeps its parent segments: `resource("/users/:user_id/profile", ...)` generates `profile_path(user_id)`.

## Path constraints

A `constraints:` hash declares the format of a path parameter. The router checks the captured segment before the controller runs. A segment that does not match the constraint does not match this route, so the framework returns its JSON 404 and the action never runs.

```ruby
get("/conversations/:id", Api::ConversationsController, :show,
  constraints: { id: /c_[0-9a-f]{8,32}/ })
```

A constraint matches the whole segment. `/conversations/c_1234abcd` matches; `/conversations/xxc_1234abcd` and `/conversations/c_1234abcdx` do not. Don't add `\A`, `\z`, `^`, or `$`; the route table refuses a boundary anchor because a constraint always covers the whole segment.

The captured value stays a String. A constraint changes which URLs reach the action, not the type of `params["id"]`. The model's declared integer columns still cast integer ids; see [Requests and Parameters](07-requests-and-parameters.md).

`resources` and `resource` take the same keyword. A constraint applies to every entry that captures the parameter, including a nested resource's parent parameter:

```ruby
resources("/posts/:post_id/comments", Api::CommentsController, format: :json,
  constraints: { post_id: /\d+/, id: /\d+/ })
```

A constraint that no entry captures raises when the route table is built. For example, `only: [:index]` removes the member entry, so a constraint on `id` has nothing to constrain. A glob (`*path`) spans segments and cannot carry a per-segment constraint.

Constraints do not change path helper names or arguments. A request that matches no route returns 404 before authentication filters run, and a constraint is not an authorization check; keep access control in the controller's filters.

## Path helpers

`gen/route_helpers.rb` turns the table into literal path methods:

```ruby
RouteHelpers.posts_path              # "/posts"
RouteHelpers.post_path(42)           # "/posts/42"
RouteHelpers.comments_path(42)       # "/posts/42/comments"
RouteHelpers.comment_path(42, 7)     # "/posts/42/comments/7"
RouteHelpers.profile_path            # "/profile"
```

A path with a dynamic segment takes one argument per segment. The generator refuses two entries that derive the same path helper name from different patterns and tells you to give one an `as:` name. `resources` and `resource` take `as:` as the helper base; the member is its singular.

## Route metadata

`RouteHelpers` only builds paths. When code needs the verb, pattern, controller, action, or declared name of a route — a filter, a policy, or an observability tool — read the route table:

```ruby
Snails::Main.route_table.each do |route|
  route.verb        # "GET"
  route.pattern     # "/posts/:id"
  route.controller  # Api::PostsController
  route.action      # :show
  route.name        # :post, or nil when the row has no as:
end
```

`route.name` is the `as:` value the row declared. For `resources` and `resource`, it is the base name; the exact collection and member helper names are generated by the path helper generator.

`Snails::Main.routes_for(controller: "Api::PostsController", action: "show")` returns every route declared for that controller and action, in table order. A pair can sit on more than one verb row, so the result is an Array; an unknown pair returns an empty Array.

The route table is read-only. `verb`, `pattern`, `controller`, `action`, and `name` are the app-facing fields; the remaining readers are matcher internals, not app API.

## Write the controller

The demo app's `PostsController` shows the pattern: a filter resolves the record once, then each action renders one response.

```ruby
module Api
  class PostsController < Api::ApplicationController
    before_action :set_post, only: [:show, :update, :destroy]

    def index
      render(json: Post.all.map { |post| post_json(post) })
    end

    def show
      render(json: post_json(@post))
    end

    def create
      form = PostForm.new(params)
      if form.valid?
        post = Post.create!({ title: form.title, body: form.body })
        render(json: post_json(post), status: :created)
      else
        render_form_errors(form)
      end
    end

    private

    def set_post
      @post = Post.find(params["id"])
    end

    def post_json(post)
      { "id" => post.id, "title" => post.title, "body" => post.body }
    end
  end
end
```

A few details matter:

- `params` is a hash keyed by strings — `params["title"]`, not `params[:title]`.
- `status:` takes a symbol (`:created`) or an integer code. Anything else raises.
- A path capture is a String. The generated model declares its integer columns and casts the value. A TEXT/UUID key stays a string.
- `before_action` runs before the listed actions. A filter that renders a response halts the chain and the action.
- An action that renders nothing returns `204 No Content`. The default isn't a bare 200 with no body.

`before_action` registration is inherited. A filter declared on a base class runs on its subclasses, before each subclass's own filters — declare a shared filter once on the base. Declaring the same filter again in a subclass with the same `only:` and `except:` doesn't run it twice. To turn an inherited filter off in one subclass, override its method with an empty body.

## Render a response

```ruby
render(json: value, status: :created)           # JSON body
render("plain text", content_type: "text/plain") # pre-encoded body
render(json: value, location: "/posts/42")      # 201 plus Location
redirect_to("/login", status: :see_other)      # 303
head(:no_content)                               # status only
send_data(bytes, type: "application/pdf")      # binary body
```

Use `head(:no_content)` for a 204 response. It sends no body, `Content-Length`, or `Transfer-Encoding`. Calling `render` with status `:no_content` or `204` raises `ArgumentError` because `render` supplies a body.

`render` takes either a positional body or `json:`, never both and never neither. `json:` encodes the value (see [Time, Dates, and JSON](17-time-dates-and-json.md)). A positional body is already encoded text. `redirect_to` sets `Location` and a 3xx status. `head` sets a status and no body. `send_data` sets a body and a content type. Its `disposition:` argument is accepted but not written to a header, so set `Content-Disposition` yourself when a client needs it.

Extra response headers are set on the controller and copied to the response:

```ruby
headers["Cache-Control"] = "public, max-age=60"
headers["X-Request-Id"] = "abc"
```

## Filters and the action context

`before_action` accepts `only:` and `except:`, each a Symbol or an Array of Symbols. A conditional filter reads `action_name`, which `process_action` sets before it runs:

```ruby
before_action :mark_create, only: :create
before_action :mark_all, except: [:show, :index]
```

A filter may render, redirect, or `head`. The request then stops before the action. An action named in a route with no method raises `NoMethodError` instead of returning an empty 200.

`process_action` is the place for app-wide handling around every action. A subclass may override it to wrap the preamble or rescue one error for every action:

```ruby
def process_action(action_name)
  super
rescue Sqlx::RecordNotFound
  head(:not_found, content_type: JSON_TYPE)
end
```

Call `super` to keep the filters, the action, and the implicit 204. An override that replaces the dispatch must call `send_action(action_name)` instead. [Error Handling](20-error-handling.md) covers the rescue patterns.

A route's forced format sets `controller.request_format`. A path extension sets `params["format"]`. With no route choice, `request_format` is `:json`.

## CORS

A browser on another origin can read your API's response only when you allow it. Cross-Origin Resource Sharing (CORS) is the browser rule that decides which origins may read a response. Set a policy in `config/environment.rb`:

```ruby
Snails.cors = Snails::Cors::Policy.new(
  origins: ["https://app.example.com"],
  allowed_methods: ["GET", "POST"],
  allowed_headers: ["Content-Type"],
  allow_credentials: true,
  max_age: 600,
  exposed_headers: ["X-Total-Count"]
)
```

The keywords name each value. `allowed_headers` lists the request headers a preflight may ask for; `exposed_headers` lists the response headers the browser may read. The defaults are an empty header list, no credentials, no preflight cache lifetime, and no exposed headers. `Snails.cors = nil` turns CORS off. Origins are exact `scheme://host[:port]` values; a trailing slash or path does not match. The policy validates its values at construction: an invalid origin, method, or header name raises `ArgumentError`. `origins: ["*"]` allows every origin; it cannot be combined with credentials. `allowed_headers: ["*"]` echoes the headers a preflight asks for.

A preflight is an `OPTIONS` request with `Origin` and `Access-Control-Request-Method`. The framework responds to it before routing and authentication: 204 with the allow headers, or 204 with no allow header when the origin, method, or header is not allowed. The dispatcher puts the allow headers on the response before the app runs, so a 404, 400, 401, or 500 the dispatcher or server builds includes them. A request the server rejects before dispatch, such as bad body framing, a 413, or a 408, gets no allow headers. Every response with an `Origin` includes `Vary: Origin`; a denied origin gets no allow header.

CORS controls which origins can read a response. It does not authenticate a request: a disallowed origin can still send one. Add `SameSite` cookies and an `Origin` check for state-changing requests; [Authentication](08-authentication.md) shows the check.

[Requests and Parameters](07-requests-and-parameters.md) covers the request object and the params hash in detail.
