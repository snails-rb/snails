require_relative "test_helper"
require_relative "harness_runner"

# Two jobs with different declared forms so the snapshot carries both an
# interval and a cron schedule.
class DeclaredIntervalJob < ActiveJob::Base
  def self.perform(data)
  end
end

class DeclaredCronJob < ActiveJob::Base
  def self.perform(data)
  end
end

# The launcher validates a producer-only start against the process queue;
# any serializing adapter passes, and this case spawns no worker loop.
class DeclarationQueueAdapter
end

# The job-declaration contract: at job-loop start the core writes one
# `job.declared` record whose `snails.job.schedules` JSON field is the
# complete set of registered recurring jobs. The cases cover both schedule
# forms, canonical cron text, and the empty declaration.
class JobDeclarationTest < TestBase
  def setup
    ActiveJob::RECURRING.clear
    ActiveJob::Scheduler::PERIODIC.clear
    ActiveJob::EXECUTORS.clear
    ActiveJob.queue_adapter = ActiveJob::ProcessQueue
    @capture = RecordCapture.new
    Snails.logger.output = CapturedLog.new
    Snails.logger.formatter = MessageOnlyFormatter.new
    Snails.logger.level = :info
    Snails.logger.flush
    Snails.logger.transport = @capture
  end

  def declared_record
    Snails.logger.flush
    @capture.records.each do |record|
      return record if record.event == "job.declared"
    end
    nil
  end

  # Interval and cron registrations are recorded together in one info
  # snapshot; each entry has its name and exactly one schedule form, with
  # the cron alias recorded as its canonical five-field expression.
  def test_declarations_are_one_snapshot
    ActiveJob.recurring(DeclaredIntervalJob, 300)
    ActiveJob.recurring(DeclaredCronJob, schedule: "@daily")
    ActiveJob.log_recurring_declarations

    record = declared_record
    assert_equal true, !record.nil?
    assert_equal :info, record.severity
    assert_equal "recurring jobs declared: 2", record.body
    schedules = JSON.parse(record.fields["snails.job.schedules"])
    assert_equal 2, schedules.length
    assert_equal "DeclaredIntervalJob", schedules[0]["name"]
    assert_equal 300, schedules[0]["interval"]
    assert_equal nil, schedules[0]["cron"]
    assert_equal "DeclaredCronJob", schedules[1]["name"]
    assert_equal nil, schedules[1]["interval"]
    assert_equal "0 0 * * *", schedules[1]["cron"]
  end

  # A process with no recurring registrations still writes the snapshot: the
  # empty list is the complete declaration set.
  def test_an_empty_snapshot_is_recorded
    ActiveJob.log_recurring_declarations

    record = declared_record
    assert_equal true, !record.nil?
    assert_equal "recurring jobs declared: 0", record.body
    assert_equal "[]", record.fields["snails.job.schedules"]
  end

  # The job launcher emits the snapshot when it starts, before spawning the
  # loops; this case runs last because `request_stop` is one-way.
  def test_launcher_records_the_declaration
    ActiveJob.recurring(DeclaredIntervalJob, 300)
    ENV["WORKER_CONCURRENCY"] = "0"
    ActiveJob.queue_adapter = DeclarationQueueAdapter
    threads = ActiveJob::Launcher.start
    ActiveJob::Launcher.request_stop
    threads.each { |thread| thread.join }

    record = declared_record
    assert_equal true, !record.nil?
    schedules = JSON.parse(record.fields["snails.job.schedules"])
    assert_equal 1, schedules.length
    assert_equal "DeclaredIntervalJob", schedules[0]["name"]
    assert_equal 300, schedules[0]["interval"]
  end
end

FixtureRunner.run(JobDeclarationTest, [
  "test_declarations_are_one_snapshot",
  "test_an_empty_snapshot_is_recorded",
  "test_launcher_records_the_declaration"
])
