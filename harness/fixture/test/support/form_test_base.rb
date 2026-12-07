require "set"
require_relative "../test_helper"
require_relative "../harness_runner"

# Snails::Form on typed attribute declarations: the readers (through
# read_attribute), input projection through the write seam,
# declaration-order errors, the private-engine boundary, and
# every failure that raises at declaration time. This file runs on a graph with
# NO I18n, so messages come from core's built-in defaults through the
# interpolation fallback — the locale branch of `resolve_message`
# (I18n present, `default:`, "translation missing") is proven by the
# standalone API spike and, beyond that, by consumer app 422 contract
# tests that assert the exact locale strings through the real I18n.

# Stands in for a Sqlx model: the uniqueness rule only calls the
# standard query entry `find_by`, so no database is involved here.

# The form classes and the shared declaration-error helper live here so
# the split contract files load them once. Only those files require this
# support; other selected bundles do not analyze the form fixtures.

class FormTakenUser
  def self.find_by(conditions)
    return { "id" => 1 } if conditions[:email] == "taken@example.test"
    return { "id" => 2 } if conditions[:email] == "not-an-email"
    return { "id" => 3 } if conditions[:email] == "scoped@example.test" && conditions[:kind] == "work"
    nil
  end
end

# The signup form mirrors the consumer app's flow: the app stores
# emails stripped + downcased, and the password short-circuit (blank ->
# too short -> too long -> confirmation) is expressed with allow_blank
# plus an `if:` guard instead of the original elsif chain. Fields are
# the row-style accessor loop — the same literal line a Sqlx model
# spells. The declarations use the call-level common options where one
# setting covers a whole call, and the rule hash where it is specific.
class FormSignupForm < Snails::Form
  attribute :email, :string
  attribute :password, :string
  attribute :password_confirmation, :string

  def email = read_attribute(:email)
  def password = read_attribute(:password)
  def password_confirmation = read_attribute(:password_confirmation)

  message_scope "activerecord.errors.models.user.attributes"

  validates :email, presence: true
  validates :email,
    uniqueness: { model: FormTakenUser },
    format: { with: /\A[^@\s]+@[^@\s]+\z/ },
    allow_blank: true
  validates :password, presence: true
  validates :password, length: { minimum: 8, maximum: 128 }, allow_blank: true
  validates :password, confirmation: true, if: :password_length_ok?
  validate :email_is_blocked

  # The app stores the email stripped + downcased; rules read it that way.
  def normalize
    write_attribute(:email, email.to_s.strip.downcase)
  end

  def password_length_ok?
    text = password.to_s
    text.length >= 8 && text.length <= 128
  end

  def email_is_blocked
    errors.add(:email, "is blocked") if email == "blocked@example.test"
  end
end

# Uniqueness with a Symbol scope and no explicit column: the lookup uses
# the attribute name and carries a second field.
class FormScopedForm < Snails::Form
  attribute :email, :string
  attribute :kind, :string

  def email = read_attribute(:email)
  def kind = read_attribute(:kind)

  validates :email, uniqueness: { model: FormTakenUser, scope: :kind }
end

# The same scope as an Array keeps the other declaration form.
class FormScopedArrayForm < Snails::Form
  attribute :email, :string
  attribute :kind, :string

  def email = read_attribute(:email)
  def kind = read_attribute(:kind)

  validates :email, uniqueness: { model: FormTakenUser, scope: [ :kind ] }
end

# Call-level common options: `if:` on presence, `allow_nil:`/`unless:`
# on length, `allow_blank:` on format, and `if:` on a custom validator.
class FormCallLevelForm < Snails::Form
  attribute :name, :string
  attribute :nickname, :string
  attribute :email, :string

  def name = read_attribute(:name)
  def nickname = read_attribute(:nickname)
  def email = read_attribute(:email)

  validates :name, presence: true, if: :name_given?
  validates :nickname, length: { minimum: 3 }, allow_nil: true, unless: :nickname_exempt?
  validates :email, format: { with: /\A[^@\s]+@[^@\s]+\z/ }, allow_blank: true
  validate :cross_check, if: :check_cross?

  def name_given?
    !name.nil?
  end

  def nickname_exempt?
    nickname == "!!"
  end

  def check_cross?
    email == "cross@example.test"
  end

  def cross_check
    errors.add(:base, "cross check failed")
  end
end

# Canonical confirmation: declared on the primary field, compared with
# the conventional `_confirmation` field.
class FormConfirmationForm < Snails::Form
  attribute :password, :string
  attribute :password_confirmation, :string

  def password = read_attribute(:password)
  def password_confirmation = read_attribute(:password_confirmation)

  validates :password, confirmation: true
end

# Confirmation whose confirmation field is missing — the declaration
# refuses it (the test calls `validates` inside the case, so the class
# body loads).
class FormMissingConfirmationForm < Snails::Form
  attribute :password, :string

  def password = read_attribute(:password)

end

# Length over a range (inclusive or exclusive); the Array case is the
# next form.
class FormLengthForm < Snails::Form
  attribute :code, :string

  def code = read_attribute(:code)

  validates :code, length: { within: 3..5 }
end

class FormExclusiveLengthForm < Snails::Form
  attribute :code, :string

  def code = read_attribute(:code)

  validates :code, length: { within: 3...5 }
end

class FormArrayLengthForm < Snails::Form
  attribute :tags, :array

  def tags = read_attribute(:tags)

  validates :tags, length: { minimum: 3 }
end

# Format without: the value must not match the pattern.
class FormFormatWithoutForm < Snails::Form
  attribute :slug, :string

  def slug = read_attribute(:slug)

  validates :slug, format: { without: /\s/ }
end

# One call, two fields, two rules: the error order is rule-major, as an
# HTTP list of errors reads when one rule fails on several fields.
class FormMultiAttributeForm < Snails::Form
  attribute :a, :string
  attribute :b, :string

  def a = read_attribute(:a)
  def b = read_attribute(:b)

  validates :a, :b, presence: true, length: { minimum: 5 }
end

# A custom validate method with a Symbol message key that nothing
# resolves (no locale entry, no I18n): the error path.
class FormDefaultScopeForm < Snails::Form
  attribute :name, :string

  def name = read_attribute(:name)

  validates :name, presence: true
  validate :name_key_missing

  def name_key_missing
    errors.add(:name, :nickname_taken) if name == "dup"
  end
end

# The guard options end to end: a rule-level `message:` override, a
# missing value skipped by allow_nil, and an `unless:` exemption.
class FormMessageForm < Snails::Form
  attribute :title, :string
  attribute :subtitle, :string

  def title = read_attribute(:title)
  def subtitle = read_attribute(:subtitle)

  validates :title, presence: { message: "must have a title" }
  validates :subtitle, length: { minimum: 3, allow_nil: true, unless: :subtitle_exempt? }

  def subtitle_exempt?
    subtitle == "!!"
  end
end

# A form that declared no attributes — construction and validates must
# both refuse with the declaration line to copy.
class FormNoFields < Snails::Form
end

# Inclusion/exclusion delimiters: an Array enum list, a numeric Range,
# an Array-valued field, and a custom object that answers include?.
class FormKindList
  def include?(value)
    value == "counter" || value == "gauge"
  end
end

class FormInclusionForm < Snails::Form
  attribute :kind, :string

  def kind = read_attribute(:kind)

  KINDS = %w[counter delta gauge].freeze

  validates :kind, presence: true
  validates :kind, inclusion: { in: KINDS }, allow_blank: true
end

class FormExclusionForm < Snails::Form
  attribute :username, :string

  def username = read_attribute(:username)

  RESERVED = %w[admin root].freeze
  validates :username, exclusion: { in: RESERVED }
end

class FormRangeInclusionForm < Snails::Form
  attribute :age, :integer

  def age = read_attribute(:age)

  validates :age, inclusion: { in: 18..99 }
end

class FormArrayInclusionForm < Snails::Form
  attribute :tags, :array

  def tags = read_attribute(:tags)

  validates :tags, inclusion: { in: %w[red green blue] }
end

class FormCustomInclusionForm < Snails::Form
  attribute :kind, :string

  def kind = read_attribute(:kind)

  validates :kind, inclusion: { in: FormKindList.new }
end

class FormSetInclusionForm < Snails::Form
  attribute :kind, :string

  def kind = read_attribute(:kind)

  KINDS = Set.new([ "counter", "gauge" ]).freeze
  validates :kind, inclusion: { in: KINDS }
end

class FormInclusionMessageForm < Snails::Form
  attribute :kind, :string

  def kind = read_attribute(:kind)

  validates :kind, inclusion: { in: %w[a b], message: "must be a or b" }
end

class FormInclusionOrderForm < Snails::Form
  attribute :a, :string
  attribute :b, :string

  def a = read_attribute(:a)
  def b = read_attribute(:b)

  validates :a, inclusion: { in: %w[x] }
  validates :b, exclusion: { in: %w[y] }
end

# Numericality: a decimal String is a number, only_integer narrows the
# accepted spelling, and the comparison options cover bounds and equality.
class FormNumericalityForm < Snails::Form
  attribute :count, :string
  attribute :ratio, :string

  def count = read_attribute(:count)
  def ratio = read_attribute(:ratio)

  validates :count, numericality: { only_integer: true, greater_than: 0 }
  validates :ratio, numericality: { greater_than_or_equal_to: 0.5, less_than: 1.5 }, allow_nil: true
end

class FormNumericalityComparisonForm < Snails::Form
  attribute :code, :integer
  attribute :rank, :integer

  def code = read_attribute(:code)
  def rank = read_attribute(:rank)

  validates :code, numericality: { equal_to: 3 }
  validates :rank, numericality: { other_than: 0, less_than_or_equal_to: 5 }, allow_nil: true
end

class FormNumericalityMessageForm < Snails::Form
  attribute :count, :integer

  def count = read_attribute(:count)

  validates :count, numericality: { greater_than: 0, message: "must be a positive count" }
end

# Bare true checks only that the value is a number.
class FormNumericalityTrueForm < Snails::Form
  attribute :count, :string

  def count = read_attribute(:count)

  validates :count, numericality: true
end

# A typed integer attribute rejects a non-integer before numericality runs;
# the rule adds the range and skips a value whose type check failed.
class FormNumericalityTypedForm < Snails::Form
  attribute :count, :integer
  def count = read_attribute(:count)

  validates :count, numericality: { greater_than: 0 }, allow_nil: true
end

# Typed attributes: the declarations supply the field names and types; the
# literal reader lines supply the readers here.
class FormAttributeForm < Snails::Form
  attribute :service, :string
  attribute :count, :integer
  attribute :received_at, :time
  attribute :payload, :hash
  attribute :tags, :array

  def service = read_attribute(:service)
  def count = read_attribute(:count)
  def received_at = read_attribute(:received_at)
  def payload = read_attribute(:payload)
  def tags = read_attribute(:tags)


  validates :service, presence: true
  validates :service, format: { with: /\A[a-z0-9][a-z0-9_-]*\z/ }, allow_blank: true
  validates :count, presence: true
  validates :payload, presence: true
end

# A normalize method that calls to_s must not hide the input type: the type
# check runs before normalize.
class FormAttributeNormalizeForm < Snails::Form
  attribute :service, :string
  def service = read_attribute(:service)


  def normalize
    write_attribute(:service, service.to_s)
  end
end

# A Float attribute accepts a Float, an Integer, or a numeric String and stores
# the Float. A non-numeric value is a type error before the format rule.
class FormFloatAttributeForm < Snails::Form
  attribute :ratio, :float
  def ratio = read_attribute(:ratio)


  validates :ratio, presence: true
  validates :ratio, format: { with: /\A-?[0-9.]+\z/ }, allow_blank: true
end

# The query-flag and default shape: a Boolean reads the wire spellings and a
# declared default fills the field the input leaves nil.
class FormBooleanDefaultForm < Snails::Form
  attribute :include_internal, :boolean, default: false
  attribute :limit, :integer, default: 50
  attribute :note, :string

  def include_internal = read_attribute(:include_internal)
  def limit = read_attribute(:limit)
  def note = read_attribute(:note)

end

# A cross-field rule reads `input_type_valid?` before it compares fields, so a
# type error stays that field's only message.
class FormCrossFieldForm < Snails::Form
  attribute :min, :integer
  attribute :max, :integer

  def min = read_attribute(:min)
  def max = read_attribute(:max)


  validate :min_at_most_max

  def min_at_most_max
    return unless input_type_valid?(:min) && input_type_valid?(:max)
    return if min.nil? || max.nil?

    errors.add(:min, "must be less than or equal to max") if min > max
  end
end

# The declaration error tests use a form with one declared attribute, so a
# rejected call can be checked to add nothing.
class FormAttributeDeclarationForm < Snails::Form
  attribute :name, :string
  def name = read_attribute(:name)

end

# Inherited declarations: the base form declares fields, a presence rule,
# a custom validate, and a message scope; subclasses inherit all of it.
class FormInheritedBaseForm < Snails::Form
  attribute :account_id, :integer
  attribute :limit, :integer, default: 10
  attribute :note, :string, default: "base note"

  def account_id = read_attribute(:account_id)
  def limit = read_attribute(:limit)
  def note = read_attribute(:note)

  message_scope "activemodel.errors.models.inherited_base.attributes"

  validates :account_id, presence: true
  validate :note_is_open

  def note_is_open
    errors.add(:note, "is closed") if note == "closed"
  end
end

# The child adds a field, redeclares `limit` with a new default and `note`
# without one, and adds its own presence rule and scope probe.
class FormInheritedChildForm < FormInheritedBaseForm
  attribute :query, :string
  attribute :limit, :integer, default: 99
  attribute :note, :string

  def query = read_attribute(:query)

  validates :query, presence: true
  validate :note_scope_probe

  def note_scope_probe
    errors.add(:note, :nickname_taken) if note == "scoped"
  end
end

# A grandchild adds one more field on top of the child's declarations.
class FormInheritedGrandchildForm < FormInheritedChildForm
  attribute :extra, :string

  def extra = read_attribute(:extra)
end

# A rule declared on the child over an inherited field.
class FormInheritedRulesChildForm < FormInheritedBaseForm
  attribute :query, :string

  def query = read_attribute(:query)

  validates :account_id, numericality: { greater_than: 0 }
end

# A type override: the child's `account_id` is a String where the base
# declared an Integer.
class FormInheritedOverrideForm < FormInheritedBaseForm
  attribute :account_id, :string
end

class FormTestBase < TestBase
  def assert_argument_error(fragment)
    raised = nil
    begin
      yield
    rescue ArgumentError => e
      raised = e
    end
    raise "expected ArgumentError containing #{fragment}" if raised.nil?
    raise "wrong message: #{raised.message}" unless raised.message.include?(fragment)
  end

  def attribute_row(overrides = {})
    {
      "service" => "svc",
      "count" => 1,
      "received_at" => Time.now.utc,
      "payload" => { "http.method" => "GET" },
      "tags" => [ "one" ]
    }.merge(overrides)
  end
end
