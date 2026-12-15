require_relative "support/form_test_base"

# Generated form readers are module methods included into the form class, and
# the generator's RBS file declares each field's type as the reader's return
# type. Spinel enforces that return seed at runtime, so a wrong-typed input
# must be cleared before normalize or valid? reads the field.

module FormBoundaryReaders
  def label = read_attribute(:label)
  def limit = read_attribute(:limit)
end

class FormBoundaryForm < Snails::Form
  include FormBoundaryReaders

  attribute :label, :string
  attribute :limit, :integer, default: 5

  def normalize
    write_attribute(:label, nil) if label.blank?
  end
end

class FormBoundaryValidateForm < Snails::Form
  include FormBoundaryReaders

  attribute :label, :string
  attribute :limit, :integer, default: 5

  validate :label_cannot_be_reserved

  def label_cannot_be_reserved
    errors.add(:label, "is reserved") if label == "reserved" || limit < 0
  end
end

class FormReaderBoundaryTest < FormTestBase
  # A failed type check clears the stored value before normalize reads the
  # field through the generated reader; valid? still reports the recorded
  # type error instead of raising TypeError.
  def test_normalize_reads_cleared_failed_value
    form = FormBoundaryForm.new({ "label" => [ "x" ], "limit" => "abc" })
    assert_equal nil, form.label
    assert_equal 5, form.limit
    assert_equal false, form.valid?
    assert_equal [ "Label must be a String", "Limit must be an Integer" ], form.errors.full_messages
    assert_equal nil, form.to_h[:label]
    assert_equal 5, form.to_h[:limit]
  end

  # A custom validation that reads a failed-type field through the generated
  # reader sees the cleared value or declared default, never a TypeError.
  def test_custom_validation_reads_cleared_failed_value
    form = FormBoundaryValidateForm.new({ "label" => { "bad" => "shape" }, "limit" => [ 1 ] })
    assert_equal false, form.valid?
    assert_equal [ "Label must be a String", "Limit must be an Integer" ], form.errors.full_messages
  end

  # A defaulted field still reads as its non-nil declared type when the input
  # failed the type check; the type error is recorded for the original input.
  def test_default_fills_failed_type_field_with_declared_type
    form = FormBoundaryValidateForm.new({ "limit" => "not-a-number" })
    assert_equal 5, form.limit
    assert_equal true, form.limit.is_a?(Integer)
    assert_equal false, form.valid?
    assert_equal [ "Limit must be an Integer" ], form.errors.full_messages
  end
end

FixtureRunner.run(FormReaderBoundaryTest, [
  "test_normalize_reads_cleared_failed_value",
  "test_custom_validation_reads_cleared_failed_value",
  "test_default_fills_failed_type_field_with_declared_type"
])
