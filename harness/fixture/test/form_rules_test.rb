require_relative "support/form_test_base"

# Snails::Form rule contracts — custom validators, call-level options, scopes, guards, and declaration rejects.
class FormRulesTest < FormTestBase
  # A custom validate method reports through errors.add with literal
  # text — no message key involved.
  def test_custom_validator_adds_string_message
    form = FormSignupForm.new({ "email" => "blocked@example.test", "password" => "password", "password_confirmation" => "password" })
    assert_equal false, form.valid?
    assert_equal [ "Email is blocked" ], form.errors.full_messages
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
end

FixtureRunner.run(FormRulesTest, [
  "test_custom_validator_adds_string_message",
  "test_call_level_options_apply_to_every_rule",
  "test_rejects_non_field_and_unknown_rule",
  "test_rejects_option_typos_and_missing_options",
  "test_unresolvable_custom_key_raises",
  "test_default_scope_used_when_undeclared",
  "test_rule_message_override",
  "test_allow_nil_and_unless_guard_rules",
  "test_cross_field_rule_reads_input_type_valid"
])
