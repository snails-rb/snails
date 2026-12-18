require_relative "test_helper"
require_relative "harness_runner"

# A job whose body snapshots health while it runs: the snapshot must report
# busy with the job's name and id even when the injected clock is far past the
# stuck threshold.
class HealthProbeJob < ActiveJob::Base
  SNAPSHOTS = []

  def self.perform(data)
    SNAPSHOTS << ActiveJob::Health.snapshot(ActiveJob::Health.now + 3600.0, 30.0)
  end
end

# ActiveJob process health (core) — loop slots, beats, running jobs, and the
# time-injected loop states. Cases cover idle, a long running job, stuck
# without work, stopped loops, validation, and the launcher wiring that
# registers and beats the scheduler and worker loops.
class JobHealthTest < TestBase
  def setup
    ActiveJob::Health::LOOPS.clear
    HealthProbeJob::SNAPSHOTS.clear
    ActiveJob.queue_adapter = ActiveJob::ProcessQueue
    ActiveJob::ProcessQueue::PENDING.clear
    ActiveJob::EXECUTORS.clear
  end

  # The process token identifies this process across snapshots and is minted
  # once as 32 hex characters.
  def test_process_token_is_stable_and_non_empty
    token = ActiveJob::Health.process_token
    assert_equal token, ActiveJob::Health.process_token
    assert_equal 32, token.length
  end

  # A loop slot is visible as alive and idle while its body runs, then reports
  # stopped after the loop ends. The snapshot is a copy and names the slot.
  def test_a_registered_idle_loop_snapshots_idle_then_stopped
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
    assert_equal "idle", loop_inside["state"]
    assert_equal nil, loop_inside["job"]
    assert_equal 0, loop_inside["restarts"]
    loop_after = after["loops"][0]
    assert_equal false, loop_after["alive"]
    assert_equal "stopped", loop_after["state"]
  end

  # The injected clock separates an idle loop from one that has not beat for
  # longer than the threshold, and a later beat clears the stuck state. A
  # non-positive threshold is rejected at the snapshot entry.
  def test_stuck_loop_without_work_uses_the_injected_clock
    ActiveJob::Health.register_loop(ActiveJob::Health::KIND_WORKER, 0)
    stuck = nil
    fresh = nil
    ActiveJob::Health.run_loop(ActiveJob::Health::KIND_WORKER, 0) do
      future = ActiveJob::Health.now + 120.0
      stuck = ActiveJob::Health.snapshot(future, 60.0)
      ActiveJob::Health.beat(future)
      fresh = ActiveJob::Health.snapshot(future + 5.0, 60.0)
    end
    stuck_loop = stuck["loops"][0]
    assert_equal true, stuck_loop["alive"]
    assert_equal "stuck", stuck_loop["state"]
    assert_equal nil, stuck_loop["job"]
    fresh_loop = fresh["loops"][0]
    assert_equal "idle", fresh_loop["state"]

    bad = false
    begin
      ActiveJob::Health.snapshot(10.0, 0)
    rescue ArgumentError
      bad = true
    end
    assert_equal true, bad
  end

  # A long running job reports busy with its name, id, and started age even
  # when its beat is past the stuck threshold; after the job ends the loop is
  # idle again with the job cleared.
  def test_a_long_running_job_reports_busy_not_stuck
    ActiveJob::Health.register_loop(ActiveJob::Health::KIND_WORKER, 0)
    ActiveJob.register_executor
    ActiveJob.enqueue(HealthProbeJob)
    after = nil
    ActiveJob::Health.run_loop(ActiveJob::Health::KIND_WORKER, 0) do
      ActiveJob::ProcessQueue.drain
      after = ActiveJob::Health.snapshot
    end
    probe = HealthProbeJob::SNAPSHOTS[0]
    busy_loop = probe["loops"][0]
    assert_equal "busy", busy_loop["state"]
    assert_equal true, busy_loop["alive"]
    job = busy_loop["job"]
    assert_equal "HealthProbeJob", job["name"]
    assert_equal true, job["id"].is_a?(Integer)
    assert_equal true, job["started_age"] > 0
    idle_loop = after["loops"][0]
    assert_equal "idle", idle_loop["state"]
    assert_equal nil, idle_loop["job"]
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
  # reports a fresh beat while running, and a stop request marks both slots
  # stopped. The stop flags are one-way process state, so this case runs last.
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
      assert_equal "idle", loops[0]["state"]
      assert_equal true, loops[0]["last_beat_age"] != nil
      assert_equal "worker_0", loops[1]["name"]
      assert_equal "worker", loops[1]["kind"]
      assert_equal 0, loops[1]["index"]
      assert_equal "idle", loops[1]["state"]
      assert_equal true, loops[1]["last_beat_age"] != nil
    end
    ActiveJob::Launcher.request_stop
    threads.each do |thread|
      thread.join
    end
    after = ActiveJob::Health.snapshot
    assert_equal "stopped", after["loops"][0]["state"]
    assert_equal "stopped", after["loops"][1]["state"]
  end
end

FixtureRunner.run(JobHealthTest, [
  "test_process_token_is_stable_and_non_empty",
  "test_a_registered_idle_loop_snapshots_idle_then_stopped",
  "test_stuck_loop_without_work_uses_the_injected_clock",
  "test_a_long_running_job_reports_busy_not_stuck",
  "test_loop_registration_rejects_duplicate_and_unknown_kind",
  "test_launcher_registers_and_beats_scheduler_and_worker_loops"
])
