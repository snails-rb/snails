require_relative "support/form_test_base"

# Snails::Form validation contracts — presence, length, confirmation, format, uniqueness, errors, and declaration order.
class FormValidationTest < FormTestBase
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
end

FixtureRunner.run(FormValidationTest, [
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
  "test_uniqueness_scope_narrows_lookup",
  "test_length_within_range",
  "test_length_counts_array_elements",
  "test_format_without_matches_the_inverse",
  "test_multi_attribute_errors_follow_rule_order",
  "test_valid_clears_previous_errors",
  "test_errors_add_contract"
])
