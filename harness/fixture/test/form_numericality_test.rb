require_relative "support/form_test_base"

# Snails::Form numericality contracts — type, bounds, comparisons, and messages.
class FormNumericalityTest < FormTestBase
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
end

FixtureRunner.run(FormNumericalityTest, [
  "test_numericality_checks_type_and_bounds",
  "test_numericality_comparison_options",
  "test_numericality_with_a_typed_integer_attribute",
  "test_numericality_true_checks_number",
  "test_numericality_message_override"
])
