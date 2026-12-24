require_relative "test_helper"
require_relative "harness_runner"

# A job whose body snapshots health while it runs: the snapshot must report
# the job's name, id, and a large last-beat age.
class HealthProbeJob < ActiveJob::Base
  SNAPSHOTS = []

  def self.perform(data)
    SNAPSHOTS << ActiveJob::Health.snapshot(ActiveJob::Health.now + 3600.0)
  end
end

# ActiveJob process health (core) — loop slots, beats, running jobs, and the
# time-injected loop ages. Cases cover loop liveness, a long running job, the
# launcher wiring that registers and beats both loop kinds, and validation.
class JobHealthTest < TestBase
  def setup
    ActiveJob::Health::LOOPS.clear
    HealthProbeJob::SNAPSHOTS.clear
    ActiveJob.queue_adapter = ActiveJob::ProcessQueue
    ActiveJob::ProcessQueue::PENDING.clear
    ActiveJob::EXECUTORS.clear
  end

  # A loop slot is visible as alive while its body runs, then reports not
  # alive after the loop ends. The snapshot is a copy and names the slot.
  def test_a_registered_loop_snapshots_alive_then_not_alive
    ActiveJob::Health.register_loop(ActiveJob::Health::KIND_WORKER, 0)
    inside = nil
    ActiveJob::Health.run_loop(ActiveJob::Health::KIND_WORKER, 0) do
      inside = ActiveJob::Health.snapshot
    end
    after = ActiveJob::Health.snapshot
    loop_inside = inside["loops"][0]
    assert_equal "worker_0", loop_inside["name"]
    assert_equal "worker", loop_inside["kind"]
    assert_equal 0, loop_inside["index"]
    assert_equal true, loop_inside["alive"]
    assert_equal nil, loop_inside["job"]
    loop_after = after["loops"][0]
    assert_equal false, loop_after["alive"]
  end

  # The injected clock measures an idle loop's last-beat age and a later beat
  # resets it; the snapshot applies no liveness threshold.
  def test_snapshot_measures_last_beat_age_with_the_injected_clock
    ActiveJob::Health.register_loop(ActiveJob::Health::KIND_WORKER, 0)
    stale = nil
    fresh = nil
    ActiveJob::Health.run_loop(ActiveJob::Health::KIND_WORKER, 0) do
      future = ActiveJob::Health.now + 120.0
      stale = ActiveJob::Health.snapshot(future)
      ActiveJob::Health.beat(future)
      fresh = ActiveJob::Health.snapshot(future + 5.0)
    end
    stale_loop = stale["loops"][0]
    assert_equal true, stale_loop["alive"]
    assert_equal true, stale_loop["last_beat_age"] >= 120.0
    assert_equal nil, stale_loop["job"]
    fresh_loop = fresh["loops"][0]
    assert_equal true, fresh_loop["alive"]
    assert_equal true, fresh_loop["last_beat_age"] < 10.0
  end

  # A long running job reports its name, id, started age, and an old last beat;
  # after the job ends the loop still reports alive with the job cleared.
  def test_a_long_running_job_reports_the_job_and_an_old_beat
    ActiveJob::Health.register_loop(ActiveJob::Health::KIND_WORKER, 0)
    ActiveJob.register_executor
    ActiveJob.enqueue(HealthProbeJob)
    after = nil
    ActiveJob::Health.run_loop(ActiveJob::Health::KIND_WORKER, 0) do
      ActiveJob::ProcessQueue.drain
      after = ActiveJob::Health.snapshot
    end
    probe = HealthProbeJob::SNAPSHOTS[0]
    running_loop = probe["loops"][0]
    assert_equal true, running_loop["alive"]
    assert_equal true, running_loop["last_beat_age"] > 3000.0
    job = running_loop["job"]
    assert_equal "HealthProbeJob", job["name"]
    assert_equal true, job["id"].is_a?(Integer)
    assert_equal true, job["started_age"] > 0
    after_loop = after["loops"][0]
    assert_equal true, after_loop["alive"]
    assert_equal nil, after_loop["job"]
  end

  # Duplicate loop slots and unknown kinds fail at registration instead of
  # producing two indistinguishable entries.
  def test_loop_registration_rejects_duplicate_and_unknown_kind
    ActiveJob::Health.register_loop(ActiveJob::Health::KIND_SCHEDULER, 0)
    duplicate = false
    begin
      ActiveJob::Health.register_loop(ActiveJob::Health::KIND_SCHEDULER, 0)
    rescue ArgumentError
      duplicate = true
    end
    assert_equal true, duplicate
    unknown = false
    begin
      ActiveJob::Health.register_loop("cleanup", 0)
    rescue ArgumentError
      unknown = true
    end
    assert_equal true, unknown
  end

  # The launcher registers both loop kinds before starting threads, each loop
  # reports a fresh beat while running, and a stop request clears alive on
  # both slots. The stop flags are one-way process state, so this case runs last.
  def test_launcher_registers_and_beats_scheduler_and_worker_loops
    ENV["WORKER_CONCURRENCY"] = "1"
    threads = ActiveJob::Launcher.start
    seen = nil
    attempts = 0
    while attempts < 200
      current = ActiveJob::Health.snapshot
      loops = current["loops"]
      if loops.length == 2 && loops[0]["alive"] && loops[1]["alive"]
        seen = current
        break
      end
      sleep(0.01)
      attempts = attempts + 1
    end
    assert_equal true, !seen.nil?
    if !seen.nil?
      loops = seen["loops"]
      assert_equal "scheduler", loops[0]["name"]
      assert_equal "scheduler", loops[0]["kind"]
      assert_equal true, loops[0]["last_beat_age"] != nil
      assert_equal "worker_0", loops[1]["name"]
      assert_equal "worker", loops[1]["kind"]
      assert_equal 0, loops[1]["index"]
      assert_equal true, loops[1]["last_beat_age"] != nil
    end
    ActiveJob::Launcher.request_stop
    threads.each do |thread|
      thread.join
    end
    after = ActiveJob::Health.snapshot
    assert_equal false, after["loops"][0]["alive"]
    assert_equal false, after["loops"][1]["alive"]
  end
end

FixtureRunner.run(JobHealthTest, [
  "test_a_registered_loop_snapshots_alive_then_not_alive",
  "test_snapshot_measures_last_beat_age_with_the_injected_clock",
  "test_a_long_running_job_reports_the_job_and_an_old_beat",
  "test_loop_registration_rejects_duplicate_and_unknown_kind",
  "test_launcher_registers_and_beats_scheduler_and_worker_loops"
])
