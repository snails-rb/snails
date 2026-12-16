require_relative "test_helper"
require_relative "harness_runner"

# A queue adapter that records whether the drain loop asked it for work; the
# stop-request case asserts a request that arrives during the poll sleep does
# not claim another drain.
class StopProbeAdapter
  CALLS = []

  def self.drain_due?
    CALLS << 1
    true
  end

  def self.drain
  end
end

# ActiveJob::Launcher (core) — the worker-thread count reader. `start` is
# the server entry; the count is also public because `process.started`
# reports it. The launcher itself is a thread spawner that the servers call
# once per server process, so only the count contract runs here.
class JobLauncherTest < TestBase
  def setup
    ENV["WORKER_CONCURRENCY"] = ""
    ActiveJob.queue_adapter = ActiveJob::ProcessQueue
  end

  # The count reader is public: process metadata reports the effective value.
  def test_concurrency_is_public
    assert_equal 1, ActiveJob::Launcher.concurrency
  end

  # The count comes from the env — one unless the app opts in.
  def test_concurrency_defaults_to_one
    assert_equal 1, ActiveJob::Launcher.concurrency
  end

  def test_concurrency_reads_the_env
    ENV["WORKER_CONCURRENCY"] = "3"
    assert_equal 3, ActiveJob::Launcher.concurrency
  end

  # Zero is producer-only mode: the server process enqueues and a separate
  # worker process drains. The worker entry rejects zero itself.
  def test_concurrency_zero_is_producer_only
    ENV["WORKER_CONCURRENCY"] = "0"
    assert_equal 0, ActiveJob::Launcher.concurrency
  end

  # A bad value fails at boot instead of silently running one worker thread: a
  # negative number, a non-number, and numbers with trailing garbage all raise.
  def test_concurrency_rejects_a_bad_env
    [ "-1", "abc", "1abc", "3.5" ].each do |value|
      ENV["WORKER_CONCURRENCY"] = value
      bad = false
      begin
        ActiveJob::Launcher.concurrency
      rescue ArgumentError
        bad = true
      end
      assert_equal true, bad
    end
  end

  # Producer-only mode on the process queue would strand every job in the
  # process that enqueued it, so `start` refuses the combination before it
  # spawns any loop.
  def test_producer_only_rejects_the_process_queue
    ENV["WORKER_CONCURRENCY"] = "0"
    bad = false
    begin
      ActiveJob::Launcher.start
    rescue ArgumentError
      bad = true
    end
    assert_equal true, bad
  end

  # The entry validation rejects the same combination without spawning loops,
  # so the server can fail before it binds a port or logs process.started.
  def test_validate_rejects_producer_only_on_the_process_queue
    ENV["WORKER_CONCURRENCY"] = "0"
    bad = false
    begin
      ActiveJob::Launcher.validate!
    rescue ArgumentError
      bad = true
    end
    assert_equal true, bad
  end

  # The entry validation accepts producer-only mode when the adapter
  # serializes across processes.
  def test_validate_accepts_producer_only_on_database_queue
    ENV["WORKER_CONCURRENCY"] = "0"
    ActiveJob.queue_adapter = ActiveJob::DatabaseQueue
    ActiveJob::Launcher.validate!
    assert_equal 0, ActiveJob::Launcher.concurrency
  end

  # A stop request ends the drain loop after its current unit: the worker
  # entry joins the loop threads `start` returned, so the thread is dead
  # after the join instead of running to process exit. A request that arrives
  # during the poll sleep does not claim another drain either. The stop flags
  # are one-way process state (like executor registration); spin-test runs
  # each case file in a fresh process, which is the isolation boundary this
  # case relies on — no later case in this file starts a loop.
  def test_request_stop_ends_the_drain_loop_without_another_drain
    ActiveJob.queue_adapter = StopProbeAdapter
    StopProbeAdapter::CALLS.clear
    thread = Thread.new { ActiveJob::Worker.run }
    sleep(0.02)
    ActiveJob::Launcher.request_stop
    thread.join
    assert_equal false, thread.alive?
    assert_equal 0, StopProbeAdapter::CALLS.length
    # One-way: loops started after the request end immediately instead of
    # running until some reset that does not exist.
    worker = Thread.new { ActiveJob::Worker.run }
    scheduler = Thread.new { ActiveJob::Scheduler.run }
    worker.join
    scheduler.join
    assert_equal false, worker.alive?
    assert_equal false, scheduler.alive?
  end
end

FixtureRunner.run(JobLauncherTest, [
  "test_concurrency_is_public",
  "test_concurrency_defaults_to_one",
  "test_concurrency_reads_the_env",
  "test_concurrency_zero_is_producer_only",
  "test_concurrency_rejects_a_bad_env",
  "test_producer_only_rejects_the_process_queue",
  "test_validate_rejects_producer_only_on_the_process_queue",
  "test_validate_accepts_producer_only_on_database_queue",
  "test_request_stop_ends_the_drain_loop_without_another_drain"
])
