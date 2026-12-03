require "set"
require_relative "test_helper"
require_relative "harness_runner"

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
  attribute :attributes, :hash
  attribute :tags, :array

  def service = read_attribute(:service)
  def count = read_attribute(:count)
  def received_at = read_attribute(:received_at)
  def attributes = read_attribute(:attributes)
  def tags = read_attribute(:tags)


  validates :service, presence: true
  validates :service, format: { with: /\A[a-z0-9][a-z0-9_-]*\z/ }, allow_blank: true
  validates :count, presence: true
  validates :attributes, presence: true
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

class FormTest < TestBase
  def assert_equal(expected, actual, msg = nil)
    raise(msg || "expected #{expected.inspect}, got #{actual.inspect}") unless expected == actual
  end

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

  # Input projection: String and Symbol keys both land on the fields,
  # a key outside the declared attributes never enters the form (unknown HTTP keys, and
  # framework state like `errors`), the reader answers through
  # read_attribute, and anything that is not a Hash is a caller bug —
  # it raises.
  def test_projects_declared_fields
    form = FormSignupForm.new({ "email" => "a@b.test", :password => "password", "device_uuid" => "ignored", "errors" => "clobber" })
    assert_equal [ "email", "password", "password_confirmation" ], FormSignupForm.field_names
    names = FormSignupForm.field_names
    names << "ghost"
    assert_equal [ "email", "password", "password_confirmation" ], FormSignupForm.field_names
    assert_equal "a@b.test", form.email
    assert_equal "password", form.password
    assert_equal nil, form.password_confirmation
    assert_equal nil, form.read_attribute(:device_uuid)
    begin
      form.write_attribute(:device_uuid, "x")
      raise "expected ArgumentError for an undeclared write"
    rescue ArgumentError => e
      assert_equal true, e.message.include?("is not a field")
    end
    assert_equal true, form.errors.is_a?(Snails::Form::Errors)
    assert_equal 0, form.errors.size
    begin
      FormSignupForm.send(:new, "a@b.test")
      raise "expected ArgumentError for a non-Hash input"
    rescue ArgumentError => e
      assert_equal true, e.message.include?("must be a Hash")
    end
  end

  # A form without fields is refused at construction with the declaration
  # line to copy — not a bare NameError.
  def test_form_without_fields_is_refused
    assert_argument_error("must declare attributes") do
      FormNoFields.new({})
    end
  end

  # Blank input: both presence rules answer with core's default text in
  # declaration order — email before password — while length skips the
  # blank value (allow_blank) and confirmation stays behind its guard.
  def test_blank_errors_keep_declaration_order
    form = FormSignupForm.new({ "email" => " ", "password" => "" })
    assert_equal false, form.valid?
    assert_equal [ "Email can't be blank", "Password can't be blank" ], form.errors.full_messages
  end

  # A duplicate email answers the uniqueness message alone.
  def test_taken_error_matches_contract
    form = FormSignupForm.new({ "email" => "taken@example.test", "password" => "password", "password_confirmation" => "password" })
    assert_equal false, form.valid?
    assert_equal [ "Email has already been taken" ], form.errors.full_messages
  end

  # Registration order is error order: uniqueness runs before format,
  # so an email that is both taken and malformed reports taken first.
  def test_taken_before_invalid_keeps_declaration_order
    form = FormSignupForm.new({ "email" => "not-an-email", "password" => "password", "password_confirmation" => "password" })
    assert_equal false, form.valid?
    assert_equal [ "Email has already been taken", "Email is invalid" ], form.errors.full_messages
  end

  # Length messages interpolate %{count} through core's own fallback,
  # one error per violation.
  def test_length_messages_interpolate_count
    short = FormSignupForm.new({ "email" => "a@b.test", "password" => "short", "password_confirmation" => "short" })
    assert_equal false, short.valid?
    assert_equal [ "Password is too short (minimum is 8 characters)" ], short.errors.full_messages

    long = FormSignupForm.new({ "email" => "a@b.test", "password" => "a" * 129, "password_confirmation" => "a" * 129 })
    assert_equal false, long.valid?
    assert_equal [ "Password is too long (maximum is 128 characters)" ], long.errors.full_messages
  end

  # Blank password: presence reports alone — length is allow_blank and
  # the confirmation guard fails, matching the original elsif chain.
  def test_blank_password_reports_only_blank
    form = FormSignupForm.new({ "email" => "a@b.test", "password" => "", "password_confirmation" => "anything" })
    assert_equal false, form.valid?
    assert_equal [ "Password can't be blank" ], form.errors.full_messages
  end

  # Short password: too_short reports alone — the `if:` guard keeps the
  # confirmation rule out of a length violation.
  def test_short_password_reports_only_too_short
    form = FormSignupForm.new({ "email" => "a@b.test", "password" => "short", "password_confirmation" => "different" })
    assert_equal false, form.valid?
    assert_equal [ "Password is too short (minimum is 8 characters)" ], form.errors.full_messages
  end

  # Mismatched confirmation on a valid-length password: exactly the
  # confirmation message, interpolated with the other field's name.
  def test_mismatch_reports_only_confirmation
    form = FormSignupForm.new({ "email" => "a@b.test", "password" => "password", "password_confirmation" => "different" })
    assert_equal false, form.valid?
    assert_equal [ "Password confirmation doesn't match Password" ], form.errors.full_messages
  end

  # The 422 detail format: blocks in declaration order (email block,
  # then password block), newline-joined.
  def test_join_orders_messages_by_declaration
    form = FormSignupForm.new({ "email" => "taken@example.test", "password" => "password", "password_confirmation" => "different" })
    assert_equal false, form.valid?
    assert_equal "Email has already been taken\nPassword confirmation doesn't match Password", form.errors.join("\n")
  end

  # The normalize hook runs before validation: spaces and case fall
  # away, so the uniqueness lookup sees the stored form of the email.
  def test_normalize_runs_before_rules
    form = FormSignupForm.new({ "email" => "  TAKEN@Example.TEST ", "password" => "password", "password_confirmation" => "password" })
    assert_equal "taken@example.test", form.email
    assert_equal false, form.valid?
    assert_equal [ "Email has already been taken" ], form.errors.full_messages
  end

  # A custom validate method reports through errors.add with literal
  # text — no message key involved.
  def test_custom_validator_adds_string_message
    form = FormSignupForm.new({ "email" => "blocked@example.test", "password" => "password", "password_confirmation" => "password" })
    assert_equal false, form.valid?
    assert_equal [ "Email is blocked" ], form.errors.full_messages
  end

  # A uniqueness scope narrows the lookup: the same email is taken for
  # one kind and free for another; the Symbol and Array scope forms
  # carry the same condition.
  def test_uniqueness_scope_narrows_lookup
    taken = FormScopedForm.new({ "email" => "scoped@example.test", "kind" => "work" })
    assert_equal false, taken.valid?
    assert_equal [ "Email has already been taken" ], taken.errors.full_messages

    free = FormScopedForm.new({ "email" => "scoped@example.test", "kind" => "home" })
    assert_equal true, free.valid?
    assert_equal true, free.errors.empty?

    array_taken = FormScopedArrayForm.new({ "email" => "scoped@example.test", "kind" => "work" })
    assert_equal false, array_taken.valid?
    assert_equal [ "Email has already been taken" ], array_taken.errors.full_messages
  end

  # valid? starts from an empty list: a failed run's errors are gone
  # after a clean run on the same instance (writes go through the seam).
  def test_valid_clears_previous_errors
    form = FormSignupForm.new({ "email" => "", "password" => "" })
    assert_equal false, form.valid?
    assert_equal true, form.errors.any?

    form.write_attribute(:email, "a@b.test")
    form.write_attribute(:password, "password")
    form.write_attribute(:password_confirmation, "password")
    assert_equal true, form.valid?
    assert_equal true, form.errors.empty?
    assert_equal 0, form.errors.size
  end

  # Declaration rejects a name that is not a declared field, a
  # non-Symbol attribute, and an unknown rule name at the call — and
  # registers nothing while doing it (a rejected validates is
  # all-or-nothing).
  def test_rejects_non_field_and_unknown_rule
    before = Snails::Form::VALIDATIONS.select { |entry| entry[0] == "FormScopedForm" }.size
    assert_equal 1, before

    assert_argument_error("is not a field") do
      FormScopedForm.validates(:emial, presence: true)
    end
    assert_argument_error("unknown validation rule :formt") do
      FormScopedForm.validates(:email, presence: true, formt: {})
    end
    assert_argument_error("expects Symbol attributes") do
      FormScopedForm.validates("email", presence: true)
    end

    after = Snails::Form::VALIDATIONS.select { |entry| entry[0] == "FormScopedForm" }.size
    assert_equal 1, after
  end

  # Declaration rejects option typos and missing required options:
  # every failure raises at load, none silently skips a rule.
  def test_rejects_option_typos_and_missing_options
    assert_argument_error("has no option :minmum") do
      FormScopedForm.validates(:email, length: { minmum: 8 })
    end
    assert_argument_error("at least one of") do
      FormScopedForm.validates(:email, length: {})
    end
    assert_argument_error("only :presence, :confirmation, and :numericality accept") do
      FormScopedForm.validates(:email, format: true)
    end
    assert_argument_error("at least one of") do
      FormScopedForm.validates(:email, numericality: {})
    end
    assert_argument_error("option :only_integer expects true or false") do
      FormScopedForm.validates(:email, numericality: { only_integer: "yes" })
    end
    assert_argument_error("option :greater_than expects a number") do
      FormScopedForm.validates(:email, numericality: { greater_than: "0" })
    end
    assert_argument_error("a Regexp") do
      FormScopedForm.validates(:email, format: { with: "[a-z]" })
    end
    assert_argument_error("not both") do
      FormScopedForm.validates(:email, format: { with: /a/, without: /b/ })
    end
    assert_argument_error("expects a Range") do
      FormScopedForm.validates(:email, length: { within: 3 })
    end
    assert_argument_error("expects a Symbol") do
      FormScopedForm.validates(:email, uniqueness: { model: FormTakenUser, column: "email" })
    end
    assert_argument_error("option :if expects a Symbol") do
      FormScopedForm.validates(:email, presence: { if: "always" })
    end
    assert_argument_error("validate has no option :message") do
      FormScopedForm.validate(:some_check, message: "x")
    end
    assert_argument_error("cannot skip nil or blank") do
      FormScopedForm.validates(:email, presence: { allow_blank: true })
    end
    assert_argument_error("String or Symbol") do
      FormScopedForm.validates(:email, presence: { message: 42 })
    end
    assert_argument_error("expects true or false") do
      FormScopedForm.validates(:email, length: { minimum: 3, allow_nil: "yes" })
    end
    assert_argument_error("is not a field") do
      FormScopedForm.validates(:password, presence: true)
    end
    assert_argument_error("expects a String") do
      FormScopedForm.message_scope(:english)
    end

    after = Snails::Form::VALIDATIONS.select { |entry| entry[0] == "FormScopedForm" }.size
    assert_equal 1, after
  end

  # errors.add contract: :base renders unprefixed, a declared field
  # prefixes with its human name (and answers on(attribute)), and an
  # unknown or non-Symbol attribute is refused.
  def test_errors_add_contract
    form = FormScopedForm.new({ "email" => "free@example.test", "kind" => "home" })
    assert_equal true, form.valid?
    form.errors.add(:base, "whole-input failure")
    form.errors.add(:email, "custom text")
    assert_equal [ "whole-input failure", "Email custom text" ], form.errors.full_messages
    assert_equal [ "custom text" ], form.errors.on(:email)

    begin
      form.errors.add(:nickname, "x")
      raise "expected ArgumentError for a name that is not a field"
    rescue ArgumentError => e
      assert_equal true, e.message.include?("is not a field")
    end
    # The Symbol/Hash parameter types refuse a String literal at compile
    # where they can; these prove the run-time entry guards raise
    # too, for values crossing the run-time boundary.
    begin
      form.errors.add("email", "x")
      raise "expected ArgumentError for a non-Symbol attribute"
    rescue ArgumentError => e
      assert_equal true, e.message.include?("Symbol")
    end
    begin
      form.errors.on("email")
      raise "expected ArgumentError for a non-Symbol on"
    rescue ArgumentError => e
      assert_equal true, e.message.include?("Symbol")
    end
  end

  # The engine and declaration internals are private where they are
  # defined: the instance engine behind valid?, the message resolver
  # behind add, and the declaration checks on the form owner. The
  # public entry points are valid? / errors.add / validates.
  def test_private_helpers_not_reachable
    form = FormSignupForm.new({})
    begin
      form.run_rule(:email, :presence, true)
      raise "expected run_rule to be private"
    rescue NoMethodError
    end
    begin
      form.check_attribute_types
      raise "expected check_attribute_types to be private"
    rescue NoMethodError
    end
    begin
      form.errors.resolve_message(:email, :blank, {})
      raise "expected resolve_message to be private"
    rescue NoMethodError
    end
    begin
      Snails::Form.check_rule_options(:presence, true)
      raise "expected check_rule_options to be private"
    rescue NoMethodError
    end
    begin
      Snails::Form.merge_rule_options(true, {})
      raise "expected merge_rule_options to be private"
    rescue NoMethodError
    end
  end

  # A Symbol message key nothing can resolve, with no I18n to ask:
  # an ArgumentError out of valid?, never an empty message.
  def test_unresolvable_custom_key_raises
    form = FormDefaultScopeForm.new({ "name" => "dup" })
    raised = nil
    begin
      form.valid?
    rescue ArgumentError => e
      raised = e
    end
    raise "expected ArgumentError from valid?" if raised.nil?
    assert_equal true, raised.message.include?("no built-in message for :nickname_taken")
  end

  # A form without message_scope resolves under its own default subtree
  # (the declared scope changes only which locale keys are asked).
  def test_default_scope_used_when_undeclared
    form = FormDefaultScopeForm.new({ "name" => "" })
    assert_equal false, form.valid?
    assert_equal [ "Name can't be blank" ], form.errors.full_messages
  end

  # A rule-level `message:` replaces the default text end to end —
  # declared, validated, and read by the engine (a declared option
  # nothing reads would be a silent failure).
  def test_rule_message_override
    form = FormMessageForm.new({ "title" => "" })
    assert_equal false, form.valid?
    assert_equal [ "Title must have a title" ], form.errors.full_messages
  end

  # allow_nil skips a missing value and unless: exempts the value the
  # method names — both keep a would-be length error off the list, and
  # an ordinary short value still reports.
  def test_allow_nil_and_unless_guard_rules
    missing = FormMessageForm.new({ "title" => "ok" })
    assert_equal true, missing.valid?

    exempt = FormMessageForm.new({ "title" => "ok", "subtitle" => "!!" })
    assert_equal true, exempt.valid?

    short = FormMessageForm.new({ "title" => "ok", "subtitle" => "ab" })
    assert_equal false, short.valid?
    assert_equal [ "Subtitle is too short (minimum is 3 characters)" ], short.errors.full_messages
  end

  # Input projection: when the input carries both "email" and :email,
  # the later spelling wins (hash order); the form never keeps two
  # copies of one field.
  def test_key_spelling_last_wins
    symbol_then_string = FormSignupForm.new({ :email => "symbol@example.test", "email" => "string@example.test" })
    assert_equal "string@example.test", symbol_then_string.email

    string_then_symbol = FormSignupForm.new({ "email" => "string@example.test", :email => "symbol@example.test" })
    assert_equal "symbol@example.test", string_then_symbol.email
  end

  # Canonical confirmation: declared on the primary field, compared with
  # the conventional `_confirmation` field. A missing confirmation is a
  # mismatch (the app's 422 contract) rather than a silent skip.
  def test_confirmation_uses_the_conventional_field
    mismatch = FormConfirmationForm.new({ "password" => "password", "password_confirmation" => "different" })
    assert_equal false, mismatch.valid?
    assert_equal [ "Password confirmation doesn't match Password" ], mismatch.errors.full_messages

    match = FormConfirmationForm.new({ "password" => "password", "password_confirmation" => "password" })
    assert_equal true, match.valid?

    missing = FormConfirmationForm.new({ "password" => "password" })
    assert_equal false, missing.valid?
    assert_equal [ "Password confirmation doesn't match Password" ], missing.errors.full_messages
  end

  # A confirmation rule needs its conventional field declared; the
  # declaration refuses before registering anything.
  def test_confirmation_field_must_be_declared
    before = Snails::Form::VALIDATIONS.select { |entry| entry[0] == "FormMissingConfirmationForm" }.size
    assert_equal 0, before

    assert_argument_error("needs the field :password_confirmation") do
      FormMissingConfirmationForm.validates(:password, confirmation: true)
    end

    after = Snails::Form::VALIDATIONS.select { |entry| entry[0] == "FormMissingConfirmationForm" }.size
    assert_equal 0, after
  end

  # Length over a range: `within:` turns into the same minimum/maximum
  # checks, including an exclusive end.
  def test_length_within_range
    short = FormLengthForm.new({ "code" => "ab" })
    assert_equal false, short.valid?
    assert_equal [ "Code is too short (minimum is 3 characters)" ], short.errors.full_messages

    exact = FormLengthForm.new({ "code" => "abcd" })
    assert_equal true, exact.valid?

    long = FormLengthForm.new({ "code" => "abcdef" })
    assert_equal false, long.valid?
    assert_equal [ "Code is too long (maximum is 5 characters)" ], long.errors.full_messages

    exclusive_ok = FormExclusiveLengthForm.new({ "code" => "abcd" })
    assert_equal true, exclusive_ok.valid?

    exclusive_long = FormExclusiveLengthForm.new({ "code" => "abcde" })
    assert_equal false, exclusive_long.valid?
    assert_equal [ "Code is too long (maximum is 4 characters)" ], exclusive_long.errors.full_messages
  end

  # Length counts an Array's elements, not the spelling of the array.
  def test_length_counts_array_elements
    short = FormArrayLengthForm.new({ "tags" => [ "a", "b" ] })
    assert_equal false, short.valid?
    assert_equal [ "Tags is too short (minimum is 3 characters)" ], short.errors.full_messages

    long_enough = FormArrayLengthForm.new({ "tags" => [ "a", "b", "c" ] })
    assert_equal true, long_enough.valid?
  end

  # Format without: a match is the failure, the inverse of `with:`.
  def test_format_without_matches_the_inverse
    spaced = FormFormatWithoutForm.new({ "slug" => "a b" })
    assert_equal false, spaced.valid?
    assert_equal [ "Slug is invalid" ], spaced.errors.full_messages

    plain = FormFormatWithoutForm.new({ "slug" => "ab" })
    assert_equal true, plain.valid?
  end

  # Inclusion reads its delimiter through include?: a member passes and a
  # non-member reports the built-in text. A blank value is skipped by
  # allow_blank, so the presence rule keeps the single blank error.
  def test_inclusion_membership_and_blank_guard
    member = FormInclusionForm.new({ "kind" => "gauge" })
    assert_equal true, member.valid?

    unknown = FormInclusionForm.new({ "kind" => "histogram" })
    assert_equal false, unknown.valid?
    assert_equal [ "Kind is not included in the list" ], unknown.errors.full_messages

    blank = FormInclusionForm.new({ "kind" => "" })
    assert_equal false, blank.valid?
    assert_equal [ "Kind can't be blank" ], blank.errors.full_messages
  end

  # Exclusion is the inverse: a reserved value reports and a free value
  # passes.
  def test_exclusion_membership
    reserved = FormExclusionForm.new({ "username" => "admin" })
    assert_equal false, reserved.valid?
    assert_equal [ "Username is reserved" ], reserved.errors.full_messages

    free = FormExclusionForm.new({ "username" => "alice" })
    assert_equal true, free.valid?
  end

  # A Range delimiter uses include?, so both bounds are inclusive.
  def test_inclusion_accepts_a_range
    inside = FormRangeInclusionForm.new({ "age" => 18 })
    assert_equal true, inside.valid?

    outside = FormRangeInclusionForm.new({ "age" => 17 })
    assert_equal false, outside.valid?
    assert_equal [ "Age is not included in the list" ], outside.errors.full_messages
  end

  # An Array value asks every element, so one bad tag fails the whole
  # field with one message.
  def test_inclusion_checks_every_array_element
    clean = FormArrayInclusionForm.new({ "tags" => [ "red", "blue" ] })
    assert_equal true, clean.valid?

    dirty = FormArrayInclusionForm.new({ "tags" => [ "red", "black" ] })
    assert_equal false, dirty.valid?
    assert_equal [ "Tags is not included in the list" ], dirty.errors.full_messages
  end

  # A custom object with include? is a valid delimiter: the rule delegates
  # membership instead of requiring an Array.
  def test_inclusion_accepts_a_custom_member_list
    member = FormCustomInclusionForm.new({ "kind" => "counter" })
    assert_equal true, member.valid?

    non_member = FormCustomInclusionForm.new({ "kind" => "delta" })
    assert_equal false, non_member.valid?
    assert_equal [ "Kind is not included in the list" ], non_member.errors.full_messages
  end

  # A Set is a valid include? delimiter: the runtime-appended rule list
  # carries it and the engine answers the same membership as an Array.
  def test_inclusion_accepts_a_set
    member = FormSetInclusionForm.new({ "kind" => "counter" })
    assert_equal true, member.valid?

    non_member = FormSetInclusionForm.new({ "kind" => "delta" })
    assert_equal false, non_member.valid?
    assert_equal [ "Kind is not included in the list" ], non_member.errors.full_messages
  end

  # Rule order is error order: inclusion on :a precedes exclusion on :b.
  def test_inclusion_and_exclusion_keep_declaration_order
    form = FormInclusionOrderForm.new({ "a" => "z", "b" => "y" })
    assert_equal false, form.valid?
    assert_equal [ "A is not included in the list", "B is reserved" ], form.errors.full_messages
  end

  # A rule-level message replaces the default text end to end.
  def test_inclusion_message_override
    form = FormInclusionMessageForm.new({ "kind" => "c" })
    assert_equal false, form.valid?
    assert_equal [ "Kind must be a or b" ], form.errors.full_messages
  end

  # Declaration refuses each unusable delimiter: missing in:, a value
  # without include?, an empty list, and the unsupported within: alias.
  # A rejected call registers nothing.
  def test_inclusion_declaration_rejects_unusable_delimiters
    before = Snails::Form::VALIDATIONS.select { |entry| entry[0] == "FormInclusionForm" }.size
    assert_equal 2, before

    assert_argument_error("needs `in:`") do
      FormInclusionForm.validates(:kind, inclusion: {})
    end
    assert_argument_error("needs `in:`") do
      FormInclusionForm.validates(:kind, inclusion: { in: nil })
    end
    assert_argument_error("expects a collection responding to include?") do
      FormInclusionForm.validates(:kind, inclusion: { in: 3 })
    end
    assert_argument_error("expects a collection responding to include?") do
      FormInclusionForm.validates(:kind, inclusion: { in: :kinds })
    end
    assert_argument_error("is empty") do
      FormInclusionForm.validates(:kind, inclusion: { in: [] })
    end
    assert_argument_error("is empty") do
      FormInclusionForm.validates(:kind, inclusion: { in: Set.new })
    end
    assert_argument_error("has no option :within") do
      FormInclusionForm.validates(:kind, inclusion: { within: %w[counter] })
    end

    after = Snails::Form::VALIDATIONS.select { |entry| entry[0] == "FormInclusionForm" }.size
    assert_equal 2, after
  end

  # Numericality reads a decimal String as a number; only_integer requires
  # an Integer or an integer String, and a failing bound reports its value.
  def test_numericality_checks_type_and_bounds
    valid = FormNumericalityForm.new({ "count" => "3", "ratio" => "1.0" })
    assert_equal true, valid.valid?

    zero = FormNumericalityForm.new({ "count" => "0" })
    assert_equal false, zero.valid?
    assert_equal [ "Count must be greater than 0" ], zero.errors.full_messages

    decimal = FormNumericalityForm.new({ "count" => "3.5" })
    assert_equal false, decimal.valid?
    assert_equal [ "Count must be an integer" ], decimal.errors.full_messages

    text = FormNumericalityForm.new({ "count" => "three" })
    assert_equal false, text.valid?
    assert_equal [ "Count is not a number" ], text.errors.full_messages

    low = FormNumericalityForm.new({ "count" => "1", "ratio" => "0.2" })
    assert_equal false, low.valid?
    assert_equal [ "Ratio must be greater than or equal to 0.5" ], low.errors.full_messages

    high = FormNumericalityForm.new({ "count" => "1", "ratio" => "2.0" })
    assert_equal false, high.valid?
    assert_equal [ "Ratio must be less than 1.5" ], high.errors.full_messages

    missing = FormNumericalityForm.new({ "count" => "1" })
    assert_equal true, missing.valid?
  end

  # The comparison options cover equality, an exclusive value, and an
  # inclusive upper bound.
  def test_numericality_comparison_options
    equal = FormNumericalityComparisonForm.new({ "code" => 2 })
    assert_equal false, equal.valid?
    assert_equal [ "Code must be equal to 3" ], equal.errors.full_messages

    other = FormNumericalityComparisonForm.new({ "code" => 3, "rank" => 0 })
    assert_equal false, other.valid?
    assert_equal [ "Rank must be other than 0" ], other.errors.full_messages

    too_high = FormNumericalityComparisonForm.new({ "code" => 3, "rank" => 6 })
    assert_equal false, too_high.valid?
    assert_equal [ "Rank must be less than or equal to 5" ], too_high.errors.full_messages

    valid = FormNumericalityComparisonForm.new({ "code" => 3, "rank" => 5 })
    assert_equal true, valid.valid?
  end

  # A typed integer attribute gets its type error first; numericality is
  # skipped for that field and adds the range for a value that did pass.
  def test_numericality_with_a_typed_integer_attribute
    valid = FormNumericalityTypedForm.new({ "count" => "3" })
    assert_equal 3, valid.count
    assert_equal true, valid.valid?

    zero = FormNumericalityTypedForm.new({ "count" => 0 })
    assert_equal false, zero.valid?
    assert_equal [ "Count must be greater than 0" ], zero.errors.full_messages

    wrong = FormNumericalityTypedForm.new({ "count" => "3.5" })
    assert_equal false, wrong.valid?
    assert_equal [ "Count must be an Integer" ], wrong.errors.full_messages

    missing = FormNumericalityTypedForm.new({})
    assert_equal true, missing.valid?
  end

  # Bare true is a number check without a bound.
  def test_numericality_true_checks_number
    valid = FormNumericalityTrueForm.new({ "count" => "2.5" })
    assert_equal true, valid.valid?

    text = FormNumericalityTrueForm.new({ "count" => "two" })
    assert_equal false, text.valid?
    assert_equal [ "Count is not a number" ], text.errors.full_messages
  end

  # A rule-level message replaces every numericality failure text.
  def test_numericality_message_override
    form = FormNumericalityMessageForm.new({ "count" => 0 })
    assert_equal false, form.valid?
    assert_equal [ "Count must be a positive count" ], form.errors.full_messages
  end

  # One call with two fields and two rules runs rule-major: both
  # presence errors, then both length errors.
  def test_multi_attribute_errors_follow_rule_order
    form = FormMultiAttributeForm.new({ "a" => "", "b" => "" })
    assert_equal false, form.valid?
    assert_equal [
      "A can't be blank",
      "B can't be blank",
      "A is too short (minimum is 5 characters)",
      "B is too short (minimum is 5 characters)",
    ], form.errors.full_messages
  end

  # Call-level common options apply to every rule in the call: `if:`
  # skips presence, `allow_nil:`/`unless:` skip length, `allow_blank:`
  # skips format, and `if:` guards the custom validator.
  def test_call_level_options_apply_to_every_rule
    clean = FormCallLevelForm.new({ "name" => "ok", "email" => "ok@example.test" })
    assert_equal true, clean.valid?

    skipped_name = FormCallLevelForm.new({ "email" => "ok@example.test" })
    assert_equal true, skipped_name.valid?

    blank_name = FormCallLevelForm.new({ "name" => "", "email" => "ok@example.test" })
    assert_equal false, blank_name.valid?
    assert_equal [ "Name can't be blank" ], blank_name.errors.full_messages

    exempt_nickname = FormCallLevelForm.new({ "name" => "ok", "nickname" => "!!", "email" => "ok@example.test" })
    assert_equal true, exempt_nickname.valid?

    short_nickname = FormCallLevelForm.new({ "name" => "ok", "nickname" => "ab", "email" => "ok@example.test" })
    assert_equal false, short_nickname.valid?
    assert_equal [ "Nickname is too short (minimum is 3 characters)" ], short_nickname.errors.full_messages

    blank_email = FormCallLevelForm.new({ "name" => "ok", "email" => "" })
    assert_equal true, blank_email.valid?

    bad_email = FormCallLevelForm.new({ "name" => "ok", "email" => "bad" })
    assert_equal false, bad_email.valid?
    assert_equal [ "Email is invalid" ], bad_email.errors.full_messages

    guarded_custom = FormCallLevelForm.new({ "name" => "ok", "email" => "cross@example.test" })
    assert_equal false, guarded_custom.valid?
    assert_equal [ "cross check failed" ], guarded_custom.errors.full_messages
  end

  def attribute_row(overrides = {})
    {
      "service" => "svc",
      "count" => 1,
      "received_at" => Time.now.utc,
      "attributes" => { "http.method" => "GET" },
      "tags" => [ "one" ]
    }.merge(overrides)
  end

  # The attribute declarations supply the field names and types; the literal
  # reader lines supply the readers here.
  def test_attribute_declaration_names_fields_and_types
    assert_equal [ "service", "count", "received_at", "attributes", "tags" ], FormAttributeForm.field_names
    types = FormAttributeForm.field_types
    assert_equal :string, types[:service]
    assert_equal :integer, types[:count]
    assert_equal :time, types[:received_at]
    assert_equal :hash, types[:attributes]
    assert_equal :array, types[:tags]

    form = FormAttributeForm.new(attribute_row)
    assert_equal "svc", form.service
    assert_equal 1, form.count
    assert_equal true, form.valid?
  end

  # A type error is reported before the format rule, and the field's validation
  # rules are skipped: a Float service would also fail format if it ran on a
  # converted string.
  def test_attribute_type_error_precedes_format_rule
    form = FormAttributeForm.new(attribute_row("service" => 1.5))
    assert_equal false, form.valid?
    assert_equal [ "Service must be a String" ], form.errors.full_messages
  end

  # An Integer attribute accepts a decimal String and stores the Integer; a
  # non-decimal String is a type error, not a silent to_i.
  def test_attribute_integer_accepts_decimal_string
    cast = FormAttributeForm.new(attribute_row("count" => "42"))
    assert_equal 42, cast.count
    assert_equal true, cast.valid?

    invalid = FormAttributeForm.new(attribute_row("count" => "4x"))
    assert_equal false, invalid.valid?
    assert_equal [ "Count must be an Integer" ], invalid.errors.full_messages
  end

  # A Float attribute accepts a Float, an Integer, or a numeric String and
  # stores the Float; a non-numeric value gets the type error before the
  # format rule.
  def test_attribute_float_accepts_numbers_and_numeric_strings
    assert_equal :float, FormFloatAttributeForm.field_types[:ratio]

    float = FormFloatAttributeForm.new({ "ratio" => 0.5 })
    assert_equal true, float.valid?
    assert_equal 0.5, float.ratio
    assert_equal true, float.ratio.is_a?(Float)

    integer = FormFloatAttributeForm.new({ "ratio" => 1 })
    assert_equal true, integer.valid?
    assert_equal 1.0, integer.ratio
    assert_equal true, integer.ratio.is_a?(Float)

    numeric = FormFloatAttributeForm.new({ "ratio" => "1e3" })
    assert_equal true, numeric.valid?
    assert_equal 1000.0, numeric.ratio
    assert_equal true, numeric.ratio.is_a?(Float)

    wrong = FormFloatAttributeForm.new({ "ratio" => "half" })
    assert_equal false, wrong.valid?
    assert_equal [ "Ratio must be a Float" ], wrong.errors.full_messages

    blank = FormFloatAttributeForm.new({ "ratio" => "" })
    assert_equal false, blank.valid?
    assert_equal [ "Ratio can't be blank" ], blank.errors.full_messages
  end

  # The hash, array, and time types reject the wrong class, including an empty
  # value of the other type.
  def test_attribute_hash_array_and_time_types
    hash = FormAttributeForm.new(attribute_row("attributes" => []))
    assert_equal false, hash.valid?
    assert_equal [ "Attributes must be a Hash" ], hash.errors.full_messages

    array = FormAttributeForm.new(attribute_row("tags" => {}))
    assert_equal false, array.valid?
    assert_equal [ "Tags must be an Array" ], array.errors.full_messages

    time = FormAttributeForm.new(attribute_row("received_at" => "2026-12-03 00:00:00"))
    assert_equal false, time.valid?
    assert_equal [ "Received at must be a Time" ], time.errors.full_messages
  end

  # The type check runs before normalize: a to_s in normalize changes the
  # stored value but leaves the type error on the form.
  def test_attribute_normalize_cannot_hide_input_type
    form = FormAttributeNormalizeForm.new({ "service" => 123 })
    assert_equal "123", form.service
    assert_equal false, form.valid?
    assert_equal [ "Service must be a String" ], form.errors.full_messages
  end

  # Nil and a blank String for a non-String type are treated as missing input:
  # the type check skips them and presence reports the required field.
  def test_attribute_nil_and_blank_are_missing
    form = FormAttributeForm.new(attribute_row(
      "service" => nil,
      "count" => nil,
      "received_at" => nil,
      "attributes" => nil,
      "tags" => nil
    ))
    assert_equal false, form.valid?
    assert_equal [
      "Service can't be blank",
      "Count can't be blank",
      "Attributes can't be blank",
    ], form.errors.full_messages

    blank = FormAttributeForm.new(attribute_row(
      "count" => "",
      "received_at" => "",
      "attributes" => "  ",
      "tags" => ""
    ))
    assert_equal false, blank.valid?
    assert_equal [
      "Count can't be blank",
      "Attributes can't be blank",
    ], blank.errors.full_messages
  end

  # A Boolean attribute reads the four wire spellings and already-boolean
  # values, and rejects every other spelling as a type error.
  def test_attribute_boolean_reads_wire_spellings
    assert_equal true, FormBooleanDefaultForm.new({ "include_internal" => "true" }).include_internal
    assert_equal true, FormBooleanDefaultForm.new({ "include_internal" => "1" }).include_internal
    assert_equal false, FormBooleanDefaultForm.new({ "include_internal" => "false" }).include_internal
    assert_equal false, FormBooleanDefaultForm.new({ "include_internal" => "0" }).include_internal
    assert_equal true, FormBooleanDefaultForm.new({ "include_internal" => true }).include_internal
    assert_equal false, FormBooleanDefaultForm.new({ "include_internal" => false }).include_internal

    invalid = FormBooleanDefaultForm.new({ "include_internal" => "yes" })
    assert_equal false, invalid.valid?
    assert_equal [ "Include internal must be a Boolean" ], invalid.errors.full_messages
  end

  # A declared default fills the field when the input leaves it nil: absent,
  # an explicit nil, and a blank String for a non-String type. An explicit
  # value wins, and a blank String for a String attribute is a value.
  def test_attribute_default_fills_missing_input
    absent = FormBooleanDefaultForm.new({})
    assert_equal false, absent.include_internal
    assert_equal 50, absent.limit
    assert_equal nil, absent.note
    assert_equal true, absent.valid?

    explicit_nil = FormBooleanDefaultForm.new({ "limit" => nil, "include_internal" => nil })
    assert_equal 50, explicit_nil.limit
    assert_equal false, explicit_nil.include_internal

    blank = FormBooleanDefaultForm.new({ "limit" => "" })
    assert_equal 50, blank.limit

    explicit = FormBooleanDefaultForm.new({ "limit" => "0" })
    assert_equal 0, explicit.limit

    blank_string = FormBooleanDefaultForm.new({ "note" => "" })
    assert_equal "", blank_string.note
  end

  # The cross-field rule compares only typed values: a wrong type reports its
  # own error and the custom rule stays out of the way. A valid pair is
  # accepted; a reversed pair is rejected.
  def test_cross_field_rule_reads_input_type_valid
    ordered = FormCrossFieldForm.new({ "min" => "1", "max" => "5" })
    assert_equal true, ordered.valid?

    reversed = FormCrossFieldForm.new({ "min" => "5", "max" => "1" })
    assert_equal false, reversed.valid?
    assert_equal [ "Min must be less than or equal to max" ], reversed.errors.full_messages

    bad_min = FormCrossFieldForm.new({ "min" => "abc", "max" => "5" })
    assert_equal false, bad_min.valid?
    assert_equal [ "Min must be an Integer" ], bad_min.errors.full_messages

    bad_max = FormCrossFieldForm.new({ "min" => "1", "max" => "abc" })
    assert_equal false, bad_max.valid?
    assert_equal [ "Max must be an Integer" ], bad_max.errors.full_messages
  end

  # Each bad declaration raises at the call and adds nothing.
  def test_attribute_declaration_rejects_bad_input
    before = FormAttributeDeclarationForm.field_names

    assert_argument_error("already declared") do
      FormAttributeDeclarationForm.attribute(:name, :string)
    end
    assert_argument_error("unknown type") do
      FormAttributeDeclarationForm.attribute(:other, :symbol)
    end
    assert_argument_error("Symbol name") do
      FormAttributeDeclarationForm.attribute("other", :string)
    end
    assert_argument_error("Symbol type") do
      FormAttributeDeclarationForm.attribute(:other, "string")
    end
    assert_argument_error("no option") do
      FormAttributeDeclarationForm.attribute(:other, :string, require: true)
    end
    assert_argument_error("must not be nil") do
      FormAttributeDeclarationForm.attribute(:other, :string, default: nil)
    end
    assert_argument_error("is not a String") do
      FormAttributeDeclarationForm.attribute(:other, :string, default: 1)
    end
    assert_argument_error("is not an Integer") do
      FormAttributeDeclarationForm.attribute(:other, :integer, default: "1")
    end
    assert_argument_error("is not a Boolean") do
      FormAttributeDeclarationForm.attribute(:other, :boolean, default: "false")
    end
    assert_argument_error("is not a Float") do
      FormAttributeDeclarationForm.attribute(:other, :float, default: 1)
    end

    assert_equal before, FormAttributeDeclarationForm.field_names
  end
end

FixtureRunner.run(FormTest, [
  "test_projects_declared_fields",
  "test_form_without_fields_is_refused",
  "test_key_spelling_last_wins",
  "test_blank_errors_keep_declaration_order",
  "test_taken_error_matches_contract",
  "test_taken_before_invalid_keeps_declaration_order",
  "test_length_messages_interpolate_count",
  "test_blank_password_reports_only_blank",
  "test_short_password_reports_only_too_short",
  "test_mismatch_reports_only_confirmation",
  "test_confirmation_uses_the_conventional_field",
  "test_confirmation_field_must_be_declared",
  "test_join_orders_messages_by_declaration",
  "test_normalize_runs_before_rules",
  "test_custom_validator_adds_string_message",
  "test_uniqueness_scope_narrows_lookup",
  "test_length_within_range",
  "test_length_counts_array_elements",
  "test_format_without_matches_the_inverse",
  "test_inclusion_membership_and_blank_guard",
  "test_exclusion_membership",
  "test_inclusion_accepts_a_range",
  "test_inclusion_checks_every_array_element",
  "test_inclusion_accepts_a_custom_member_list",
  "test_inclusion_accepts_a_set",
  "test_inclusion_and_exclusion_keep_declaration_order",
  "test_inclusion_message_override",
  "test_inclusion_declaration_rejects_unusable_delimiters",
  "test_numericality_checks_type_and_bounds",
  "test_numericality_comparison_options",
  "test_numericality_with_a_typed_integer_attribute",
  "test_numericality_true_checks_number",
  "test_numericality_message_override",
  "test_multi_attribute_errors_follow_rule_order",
  "test_call_level_options_apply_to_every_rule",
  "test_valid_clears_previous_errors",
  "test_rejects_non_field_and_unknown_rule",
  "test_rejects_option_typos_and_missing_options",
  "test_errors_add_contract",
  "test_private_helpers_not_reachable",
  "test_unresolvable_custom_key_raises",
  "test_default_scope_used_when_undeclared",
  "test_rule_message_override",
  "test_allow_nil_and_unless_guard_rules",
  "test_attribute_declaration_names_fields_and_types",
  "test_attribute_type_error_precedes_format_rule",
  "test_attribute_integer_accepts_decimal_string",
  "test_attribute_float_accepts_numbers_and_numeric_strings",
  "test_attribute_hash_array_and_time_types",
  "test_attribute_normalize_cannot_hide_input_type",
  "test_attribute_nil_and_blank_are_missing",
  "test_attribute_boolean_reads_wire_spellings",
  "test_attribute_default_fills_missing_input",
  "test_cross_field_rule_reads_input_type_valid",
  "test_attribute_declaration_rejects_bad_input"
])
