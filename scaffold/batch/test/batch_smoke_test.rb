# Batch smoke — the batch contract: the built binary runs the app's
# `batch_run` once and exits 0.
#
# Cases run the app binary as a subprocess (`run_batch` from the core
# harness library); the harness batch mode builds it and names it in
# BATCH_BIN. Put batch cases beside this file; in a bundle process only the
# selected file's class is defined (`Snails::Harness.file_selected?`).
require_relative "support/test_helper"

if Snails::Harness.file_selected?
  class BatchSmokeTest < Snails::Harness::BatchTest
    test "batch binary exits 0" do
      result = run_batch
      assert_exit_status(0, result)
    end
  end
end
