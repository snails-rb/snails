# Forms and Validation

When a request brings user input, `Snails::Form` copies the input hash into the declared attributes and checks the declared attribute types. It runs your validations in declaration order and collects the errors in that order. The controller writes the row only when `valid?` passes. The 422 body is the ordered message list.

## Declare a form

A form declares its input attributes with `attribute`, then adds validations to them. Each attribute is one field in the input hash. The demo app that `--scaffold` adds has a `PostForm` that checks the posts input before the controller writes it:

```ruby
class PostForm < Snails::Form
  attribute :title, :string
  attribute :body, :string

  validates :title, presence: true
  validates :title, length: { minimum: 3, maximum: 120 }, allow_blank: true
  validates :body, presence: true
  validate :title_cannot_contain_html

  def title_cannot_contain_html
    return unless title.is_a?(String)

    errors.add(:title, "must not contain HTML") if title.include?("<")
  end
end
```

`attribute` declares the attribute name and the type the input must have. The build generates the `title` and `body` readers from those declarations; `form.title` works after the build. Every form declares its attributes this way; there is no untyped form. An input key outside the declared attributes is ignored. A missing attribute reads `nil` unless the declaration gives it a default. The form accepts a Hash and raises `ArgumentError` for anything else. `write_attribute` is the only writer; there are no generated setters. `normalize` runs once after the type check when you need to trim, downcase, or otherwise clean up input:

```ruby
def normalize
  write_attribute(:title, title.strip) if title.is_a?(String)
end
```

`normalize` changes a value, not its type. A declared String is already a String (or `nil` when the input failed the type check); there is no need for `to_s`, and a `to_s` there cannot hide a recorded type error. `valid?` clears the error list, adds the type errors recorded from the input, runs the validations in declaration order, and returns `true` when none failed. Calling it again starts fresh.

Declare attributes before `validates` uses them; `validates` checks the names against the declared attributes.

## Attribute types

`attribute` accepts seven types.

| Type | Accepted input |
|---|---|
| `:string` | a String |
| `:integer` | an Integer, or a strict decimal String (`"42"`, `"-7"`) cast to Integer |
| `:float` | a Float, an Integer, or a numeric String (`"0.5"`, `"-2"`, `"1e3"`) cast to Float |
| `:time` | a Time |
| `:hash` | a Hash |
| `:array` | an Array |
| `:boolean` | true or false, or the strings `"true"`, `"false"`, `"1"`, `"0"` cast to a boolean |

A JSON body keeps its scalar types. A JSON number sent to a `:string` field is a type error; the same field sent as form data arrives as a String and passes. The form does not coerce a value that has the wrong type.

The type check runs before `normalize`. A value of the wrong type gets its own error, such as `"Count must be an Integer"`, and the attribute's validations are skipped. So a wrong type produces one clear error, not a format error from a converted string. The wrong-typed value is cleared to `nil` (or to its declared default), so the generated reader keeps returning the declared type and `normalize` and custom validations read `nil` (or the default) instead of the wrong type. A nil value, or a blank String for a non-String type, is treated as missing input: the type check skips it and `presence` reports the required attribute.

`default:` fills a field when the input leaves it missing, including a value the type check cleared. The value belongs to the declaration, not the input: it must already have the declared type, and `nil` is rejected when the form loads. A field with a default is never nil after `new`, so its generated reader never returns nil.

```ruby
class TraceQueryForm < Snails::Form
  attribute :service, :string
  attribute :limit, :integer, default: 50
  attribute :include_internal, :boolean, default: false
end

form = TraceQueryForm.new({})
form.limit             # => 50
form.include_internal  # => false
```

The type check rejects any spelling other than the four above, so `include_internal` needs no extra validation. `numericality` bounds the limit, and the type check rejects a non-integer value before that validation runs:

```ruby
validates :limit, numericality: { greater_than_or_equal_to: 1, less_than_or_equal_to: 200 }
```

The type check runs for every form against its declared attribute types; there is no untyped form.

## Inherit from a base form

A form can subclass another form. The subclass inherits the base form's fields, defaults, validations, and message scope, ancestors first — declare the shared input contract once on the base:

```ruby
class ApplicationForm < Snails::Form
  attribute :account_id, :integer
  validates :account_id, presence: true
end

class LogQueryForm < ApplicationForm
  attribute :limit, :integer, default: 50
end
```

`LogQueryForm` accepts `account_id` and `limit`, and fills `50` for a missing `limit`. The base form's validations run before the subclass's own validations, so a missing `account_id` is reported first. Redeclaring a field in the subclass overrides its type and default and keeps the base declaration's position; redeclaring without `default:` removes the base default. Declaring the same field twice in one form still raises.

## Read all fields

`to_h` returns every declared field in declaration order, with a Symbol key for each field name. It returns the value the form holds after it reads the input, fills declared defaults, and runs `normalize`, so a missing field is `nil` and a declared default is already filled. Each call returns a new Hash, and the values keep their declared type (a wrong-typed input is cleared like a missing field). `to_h` follows Ruby's standard method for converting an object to a Hash.

```ruby
form = PostForm.new({ "title" => "Hello", "body" => "World" })
form.to_h
# => { title: "Hello", body: "World" }
```

`to_h` is a reserved field name. A field with that name would replace the whole-form Hash reader, so `attribute` raises an `ArgumentError`. `attributes` is not a form method: a form may declare it as a field, and `form.attributes` then reads that field. Use `to_h` when you need every field.

## Validations

| Validation | Options | What it checks |
|---|---|---|
| `presence: true` | — | the value is neither nil nor blank |
| `length` | `minimum:`, `maximum:`, `is:`, `within: Range` | string size (Array/Hash size for collections) |
| `format` | `with: Regexp` or `without: Regexp` | the whole string matches, or doesn't match |
| `inclusion` | `in: collection` | the value is in the collection |
| `exclusion` | `in: collection` | the value isn't in the collection |
| `numericality` | `only_integer:`, `greater_than:`, `greater_than_or_equal_to:`, `equal_to:`, `less_than:`, `less_than_or_equal_to:`, `other_than:` | the value is a number and satisfies the bounds |
| `uniqueness` | `model:`, `column:`, `scope:` | no other row holds this value |
| `confirmation: true` | — | the `*_confirmation` sibling matches |
| `validate :method` | `if:`, `unless:` | your own validation, reported with `errors.add` |

`length` takes `minimum:`/`maximum:`/`is:` or one `within:` Range, not both. `is:` is exact. `inclusion` and `exclusion` compare with the collection's own `include?`. For an Array value, every element is checked. `uniqueness` reads `model.find_by` with the column (the attribute name by default) and any `scope:` fields. It doesn't write a lock, so a concurrent insert can still win the race and appear as `Sqlx::RecordNotUnique`.

`numericality` also accepts bare `true` for a number check. A decimal String is read as a number, and `only_integer: true` additionally requires an Integer or an integer String. A form that declares `attribute :integer` already rejects a non-integer, so the validation carries the range there:

```ruby
validates :account_id, presence: true
validates :account_id, numericality: { greater_than: 0 }, allow_nil: true
```

A nil value is not a number by default. With `presence`, add `allow_nil: true` to `numericality` so a missing value reports only the presence error.

`confirmation: true` belongs on the field being confirmed, not on the confirmation field. For `validates :password, confirmation: true`, the form must also declare `password_confirmation`. The validation compares `password` with that sibling.

A custom validation is an instance method that calls `errors.add`. A name that doesn't exist raises on the first `valid?` instead of skipping silently.

A custom validation sees every field, including one that failed its type check. Before a cross-field comparison, call `input_type_valid?(:field)` so the type error stays that field's only message:

```ruby
validate :min_at_most_max

def min_at_most_max
  return unless input_type_valid?(:min) && input_type_valid?(:max)
  return if min.nil? || max.nil?

  errors.add(:min, "must be less than or equal to max") if min > max
end
```

## Options that soften a validation

`allow_blank: true` skips a validation when the value is blank; `allow_nil: true` skips it when the value is nil. `if:` and `unless:` take a Symbol method name and run the validation only when that method says so:

```ruby
validates :password, length: { minimum: 8 }, allow_blank: true
validates :password, confirmation: true, if: :password_length_ok?
validates :email, presence: true, if: :email_required?
```

The common options can be declared at the `validates` call level and apply to every validation in that call:

```ruby
validates :nickname, length: { maximum: 40 }, format: { with: /\A[a-z_]+\z/ }, allow_blank: true
```

A value in the validation's options wins over the call-level default. `presence` refuses `allow_blank` and `allow_nil` — a validation that can never fail is a mistake. `message:` belongs inside the validation's options, not at the call level. A String is used as written, and a Symbol is resolved through the message scope.

## Collect the errors

```ruby
form = PostForm.new({ "title" => "", "body" => "" })
form.valid?            # => false
form.errors.size       # => 2
form.errors.full_messages
# => ["Title can't be blank", "Body can't be blank"]
```

Messages come from the default English table, or from `I18n` under the form's scope when the app has registered a locale. `message_scope` points at a locale subtree:

```ruby
class SignupForm < Snails::Form
  message_scope "activemodel.errors.models.signup.attributes"
end
```

Without `message_scope`, keys resolve under `activemodel.errors.models.<form_name>.attributes`. A custom String message is never looked up. A Symbol key with no built-in default and no `I18n` raises rather than rendering an empty line.

The errors object provides `full_messages`, `join(separator)`, `on(:field)`, `empty?`, `any?`, and `size`. `errors.add(:base, "...")` records a message not tied to a field.

## Save it yourself

A form knows nothing about saving. When validation passes, the controller writes the row:

```ruby
def create
  form = PostForm.new(params)
  if form.valid?
    post = Post.create!({ title: form.title, body: form.body })
    render(json: post_json(post), status: :created)
  else
    render_form_errors(form)
  end
end
```

The demo app's `render_form_errors` turns `form.errors.full_messages` into `{"errors": [...]}` with a 422 status: the server received and understood the body, but its content is not acceptable. The built-in validations read the database only for `uniqueness`.

A query form that fails validation gets a 400 instead: the query string is part of the URL, so an invalid value makes the request itself malformed.

```ruby
def index
  form = TraceQueryForm.new(params)
  unless form.valid?
    render(json: { "errors" => form.errors.full_messages }, status: :bad_request)
    return
  end

  # Read the rows with the form's fields.
end
```

`Snails::Form` never raises on invalid input; the controller renders the status. [Requests and Parameters](07-requests-and-parameters.md) shows the params the form receives. [Error Handling](20-error-handling.md) lists the status for each input error.
