# Rails-style Guide

Snails is Rails-like on purpose, but the idioms still differ in places. This chapter collects the layout and writing conventions that production apps converged on. [Coming from Rails](04-coming-from-rails.md) covers what exists; this chapter covers where code goes and how it is shaped.

## Model layout

Put association readers at the top of the model, right after `table_name`, as one contiguous block with no blank lines inside it. This mirrors where `belongs_to` and `has_many` lines sit in a Rails model.

```ruby
class Discount < Sqlx::Base
  def self.table_name = "discounts"

  def coupon = Coupon.find_by({ id: coupon_id })
  def promotion_code = PromotionCode.find_by({ id: promotion_code_id })
  def user = User.find_by({ id: user_id })
  def subscription = Subscription.find_by({ id: subscription_id })

  # class << self scopes and domain methods follow below
end
```

The rules behind the shape:

| In Rails | In Snails |
|---|---|
| `belongs_to :user, optional: true` | A one-line reader: `def user = User.find_by({ id: user_id })` |
| `has_many :invoices` | `def invoices = Invoice.fetch_many({ user_id: id })`, plus an `invoice_ids` companion when callers need ids |
| `has_one -> { order(id: :desc) }` | `find_by(..., order: :desc)` in a `current_*` reader at the top of the file |
| Automatic `created_at`/`updated_at` | The write entries fill both columns when the caller passes neither. Do not assign them by hand. |
| `belongs_to` with a nil foreign key answers nil | `find_by({ id: nil })` also answers nil. A nil/0 guard line before `find_by` only repeats the query's own answer. |

Enum readers come next, as one block: the enum constant, the label reader, then a predicate/writer pair per value.

```ruby
DURATION = Sqlx::Base.enum(once: 0, forever: 1, repeating: 2)

def duration = DURATION.label(read_attribute(:duration))
def once? = DURATION.label?(read_attribute(:duration), :once)
def once! = DURATION.writer(table: "coupons", column: "duration").write!(id, :once)
```

Class-level scopes (`class << self`) follow the associations, and domain instance methods come last. A reader's comment stays attached to its method when you move it.

## Filters

Register a guard once on the shared base when every action needs it. Filter registration is inherited, so subclasses do not repeat it.

```ruby
class ApplicationController < ActionController::API
  before_action :underscore_params!
end

class Api::ApplicationController < ApplicationController
  before_action :authenticate_request
end
```

Per-action guards still belong on the controller, with `only:`/`except:`:

```ruby
before_action :enforce_cooldown, only: :create
```

Concerns are plain modules. There are no `included` hooks to lean on: the concern supplies methods, and each controller `include`s it and registers the filters it needs.

## Forms

Share base declarations through form inheritance instead of copying rules between forms:

```ruby
class PasswordCredentialForm < Snails::Form
  attribute :password, :string
  attribute :password_confirmation, :string

  def self.validates_password_rules
    validates :password, presence: true
    validates :password, length: { minimum: 8, maximum: 128 }, allow_blank: true
    validates :password, confirmation: true, if: :password_length_ok?
  end
end

class SignupForm < PasswordCredentialForm
  attribute :email, :string

  validates :email, presence: true
  validates_password_rules # call order decides the error message order
end
```

Declaration order is part of the contract: ancestors declare first, so a subclass that needs its own errors first calls the shared rules after its own `validates` lines. See [Forms](13-forms.md).

## Authentication and sessions

Snails gives you HTTP authentication helpers and signed cookies, not a session store. The session itself is app code.

The production pattern is a small concern:

- Issue a signed token cookie at sign-in (`cookies.signed` or your own verifier).
- Verify it in a `before_action` and answer 401 without touching the database on failure.
- Fail closed when the signing secret is missing: the session paths answer 503 instead of accepting anything.
- Check `Origin` on state-changing requests; `SameSite` limits when the browser sends the cookie, and the Origin check decides whether the request may change state.

See [Authentication](08-authentication.md) for the cookie and token building blocks.

## Routing and hosts

Keep one route table per app in `config/routes.rb` and use the generated path helpers. Host splitting is a deployment concern, not a routing one: separate services behind separate hostnames (one per tunnel, proxy rule, or container) instead of host constraints in the route DSL.

## Rate limiting, until the framework ships it

There is no public rate-limit rule table yet. Production apps use an app-local version in the shape the framework is converging on:

```ruby
RateLimit.throttle("api_login/ip", limit: 5, period: 60) do |req|
  RateLimit.client_ip(req) if req.post? && req.path == "/login"
end
```

Named rules with a limit, a period, and a key block; fixed windows over the process cache; a 429 whose shape and fixed locale are part of the API contract. The store is process-local, so this is exact only for a single worker. Treat it as an application boundary, not a security perimeter.

## Anti-patterns

These are the Rails habits that misfire here:

- Generating associations or enum methods with `define_method` loops. Explicit methods survive the AOT tooling and read better; a generator, when one lands, will emit explicit code.
- Hand-assigning `created_at`/`updated_at` in write payloads.
- Nil/0 guard lines before `find_by` on a foreign key.
- Copying a filter registration into every controller when the shared base can carry it.
- `included do ... end` concern DSL. Plain modules plus explicit registration instead.
- Expecting server-rendered HTML. Snails answers JSON; the frontend is a separate app.
- Hardcoding error strings in controllers. Keep them in locale files so the contract can be checked in one place.
