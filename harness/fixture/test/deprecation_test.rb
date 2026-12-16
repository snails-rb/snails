require_relative "test_helper"
require_relative "harness_runner"

# Snails::Deprecation — one owner for deprecation notices: the mode
# default behavior, an app-set behavior, once-per-feature reporting,
# and rejection of an unknown behavior. Cases restore the test-mode
# default (:stderr) before asserting, so case order cannot leak state.
class DeprecationTest < TestBase
  # A fresh process in the test mode reports to stderr by default.
  def test_default_behavior_is_stderr_in_test_mode
    assert_equal :stderr, Snails::Deprecation.behavior
  end

  # In :raise mode the first notice for a feature raises the
  # deprecation error instead of printing.
  def test_warn_raises_in_raise_mode
    Snails::Deprecation.behavior = :raise
    raised = false
    begin
      Snails::Deprecation.warn("deprecation_test raise probe", removed_in: "1.8.0")
    rescue Snails::Deprecation::Error
      raised = true
    end
    Snails::Deprecation.behavior = :stderr
    assert_equal true, raised
  end

  # A feature is reported once: after the first notice (even one that
  # raised and was rescued), the same feature is silent, while a new
  # feature still reports.
  def test_warn_reports_each_feature_once
    Snails::Deprecation.behavior = :raise
    second_raised = false
    other_raised = false
    begin
      Snails::Deprecation.warn("deprecation_test dedupe probe", removed_in: "1.8.0")
    rescue Snails::Deprecation::Error
    end
    begin
      Snails::Deprecation.warn("deprecation_test dedupe probe", removed_in: "1.8.0")
    rescue Snails::Deprecation::Error
      second_raised = true
    end
    begin
      Snails::Deprecation.warn("deprecation_test dedupe other probe", removed_in: "1.8.0")
    rescue Snails::Deprecation::Error
      other_raised = true
    end
    Snails::Deprecation.behavior = :stderr
    assert_equal false, second_raised
    assert_equal true, other_raised
  end

  # In :silence mode a notice neither prints nor raises.
  def test_warn_is_silent_in_silence_mode
    Snails::Deprecation.behavior = :silence
    reached = false
    Snails::Deprecation.warn("deprecation_test silence probe", removed_in: "1.8.0")
    reached = true
    Snails::Deprecation.behavior = :stderr
    assert_equal true, reached
  end

  # A behavior outside the four known values is refused at the setter
  # and leaves the behavior in effect unchanged.
  def test_unknown_behavior_is_rejected
    raised = false
    begin
      Snails::Deprecation.behavior = :nope
    rescue ArgumentError
      raised = true
    end
    assert_equal true, raised
    assert_equal :stderr, Snails::Deprecation.behavior
  end
end

FixtureRunner.run(DeprecationTest, [
  "test_default_behavior_is_stderr_in_test_mode",
  "test_warn_raises_in_raise_mode",
  "test_warn_reports_each_feature_once",
  "test_warn_is_silent_in_silence_mode",
  "test_unknown_behavior_is_rejected"
])
