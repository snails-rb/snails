require_relative "support/form_test_base"

# Snails::Form inclusion/exclusion contracts — ranges, arrays, sets, custom lists, and declaration order.
class FormInclusionTest < FormTestBase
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
end

FixtureRunner.run(FormInclusionTest, [
  "test_inclusion_membership_and_blank_guard",
  "test_exclusion_membership",
  "test_inclusion_accepts_a_range",
  "test_inclusion_checks_every_array_element",
  "test_inclusion_accepts_a_custom_member_list",
  "test_inclusion_accepts_a_set",
  "test_inclusion_and_exclusion_keep_declaration_order",
  "test_inclusion_message_override",
  "test_inclusion_declaration_rejects_unusable_delimiters"
])
