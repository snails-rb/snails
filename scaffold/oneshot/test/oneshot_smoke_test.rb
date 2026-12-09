# Oneshot smoke — the oneshot contract: the built binary runs the app's
# `oneshot_run` once and exits 0.
#
# Cases run the app binary as a subprocess (`run_oneshot` from the core
# harness library); the harness oneshot mode builds it and names it in
# ONESHOT_BIN. Put oneshot cases beside this file; in a bundle process only the
# selected file's class is defined (`Snails::Harness.file_selected?`).
require_relative "support/test_helper"

if Snails::Harness.file_selected?
  class OneshotSmokeTest < Snails::Harness::OneshotTest
    test "oneshot binary exits 0" do
      result = run_oneshot
      assert_equal(0, result.exit_status)
    end
  end
end
