# The DB-backed queue adapter: jobs and occurrences travel as rows in the
# queue tables, so queued work survives a restart and every process sees it.
# An enqueue stores the current trace metadata in the row's message metadata,
# so the run can link back to the enqueue span or continue its trace.
#
# Per-row transitions belong to `Snails::Queue::Job`; this adapter owns the
# queue policy (the orphan window and delivery retry). Retention is an opt-in
# `Snails::Queue::PruneJob`.

module ActiveJob
  class DatabaseQueue
    # A job still marked `running` after this long is treated as orphaned: the
    # process that claimed it may be dead, and nothing here can tell that apart
    # from a run that simply takes long. The drain records the row failed and
    # leaves it out of the queue — how long a job may run is the app's decision,
    # and a second run could duplicate work the first one is still doing (Solid
    # Queue records a dead process's job the same way).
    ORPHANED_AFTER = 1.hour

    # What a row's `last_error` says when the orphan window passes. It names the
    # window above, so an operator reading the row sees the rule that applied.
    ORPHANED_ERROR = "orphaned run: no completion within 1 hour"

    # The most rows one drain runs — the rest waits for the next
    # drain, so one slow queue never holds the worker loop.
    BATCH_SIZE = 10

    # The seconds between idle drains: a drain that fills its batch
    # keeps the loop coming straight back on its 50ms poll, so this
    # interval limits only the idle check — the database sees one drain
    # per interval instead of one per poll while the queue is empty.
    DRAIN_INTERVAL_SECONDS = 1

    # The clock of the last drain — epoch seconds, shared state by
    # design: one adapter object serves the process's worker loop.
    LAST_DRAIN_AT = [ 0 ]

    # True when the last drain ran `BATCH_SIZE` rows — a full drain
    # means more due rows may be waiting, so the loop comes straight
    # back instead of waiting out the clock. A shorter drain clears it,
    # so an idle queue still checks once per second and no more.
    LAST_DRAIN_WAS_FULL = [ false ]

    # Guards the two flags above. `WORKER_CONCURRENCY` runs several
    # worker threads in one process, and they read/write these together; the
    # lock covers the flags only, never a drain's job time.
    DRAIN_FLAGS_LOCK = Mutex.new

    # The most attempts a delivery failure gets before it becomes a failed
    # row. A delivery failure means this binary could not execute the row:
    # the stored name has no class here, or the payload JSON cannot be
    # decoded. That is a mixed-version deploy or bad stored data, not a job
    # body failure, and a process that can execute the row may still claim it.
    DELIVERY_MAX_ATTEMPTS = 10

    # The first delivery retry waits this long; each later retry doubles it.
    # The first delay is short enough to hand a row to a newly deployed
    # process quickly.
    DELIVERY_RETRY_SECONDS = 30

    # The longest delivery retry delay — the doubling stops here so a slow
    # rolling deploy still retries at a bounded pace.
    DELIVERY_MAX_DELAY_SECONDS = 600

    # enqueue a job due now: write one pending row and return. The body does
    # not travel — the row carries the name, payload, and message metadata, and
    # a drain (this process or another) resolves them when the row is claimed.
    #
    # @param job_name [String] the job's name — the stored constant path
    # @param work [Proc] the job, closed over its arguments (unused
    #   here — the row is the job)
    # @param payload [Object, nil] the serializable arguments, stored
    #   as JSON text (nil for a payload-less job)
    # @return [void]
    def self.enqueue(job_name, work, payload)
      now = Time.now.utc
      Snails::Queue::Job.enqueue!(
        job_name, payload, now, now,
        metadata: Trace.current_trace_metadata
      )
    end

    # enqueue a delayed one-off: the row waits in pending until a drain's clock
    # passes `scheduled_at`. A one-off is NOT deduplicated: every call writes
    # its own row, so the same name and run time with different payloads are
    # different jobs.
    #
    # @param job_name [String] the job's name — the stored constant path
    # @param work [Proc] the job, closed over its arguments (unused here)
    # @param payload [Object, nil] the serializable arguments (JSON text)
    # @param scheduled_at [Time] the run time — the typed Time parameter is the
    #   contract, so a non-Time never reaches the row (the .rbs pins it)
    # @return [void]
    def self.enqueue_at(job_name, work, payload, scheduled_at)
      now = Time.now.utc
      Snails::Queue::Job.enqueue!(
        job_name, payload, scheduled_at, now,
        metadata: Trace.current_trace_metadata
      )
    end

    # the recurring half: one row per (name, interval start), so several
    # processes running the same callback still queue the occurrence once. The
    # occurrence-table insert and the queue row are one transaction — a
    # collision there (another process won) answers false with no row written,
    # so the occurrence table never keeps an occurrence whose row was lost. A
    # one-off `enqueue_at` never comes through here.
    #
    # @param name [String] the job's name — the stored constant path
    # @param work [Proc] the job, closed over its arguments (unused here)
    # @param payload [Object, nil] the serializable arguments (unused —
    #   a recurring job carries none)
    # @param scheduled_at [Time] the interval's start, as the callback
    #   computed it (`ActiveJob.scheduled_at_for`)
    # @return [Boolean] true when this call queued the occurrence
    def self.enqueue_once(name, work, payload, scheduled_at)
      now = Time.now.utc
      metadata = Trace.current_trace_metadata
      begin
        Sqlx::Base.transaction do
          Snails::Queue::Occurrence.insert!(name, scheduled_at, now)
          Snails::Queue::Job.enqueue!(
            name, payload, scheduled_at, now,
            metadata: metadata
          )
        end
        true
      rescue Sqlx::RecordNotUnique
        false
      end
    end

    # whether a drain is due: the interval passed since the last drain, OR the
    # last drain ran a full batch. A full batch means more due rows may be
    # waiting, so a worker thread (its 50ms poll) comes straight back and works
    # through the backlog; a shorter drain clears the flag and the idle interval
    # takes over. What runs inside a drain is decided by the rows, not by this
    # check. The read is mutex-guarded: concurrent worker threads share the
    # flags.
    #
    # @return [Boolean] true when a drain should run
    def self.drain_due?
      DRAIN_FLAGS_LOCK.synchronize do
        LAST_DRAIN_WAS_FULL[0] || (Time.now.to_i - LAST_DRAIN_AT[0] >= DRAIN_INTERVAL_SECONDS)
      end
    end

    # release orphaned claims, then run up to `BATCH_SIZE` due rows oldest
    # first, and answer how many ran. A delivery failure (no handler here, or
    # an unreadable payload) returns its row to pending; a raising body is
    # recorded as failed; the drain moves on either way — one bad job never
    # costs the queue the rest. A worker thread calls this under its own
    # database lease, and several worker threads may call it at once: the
    # claim is a single atomic UPDATE, so the rows are split between them and
    # never duplicated (a claim that lost the race answers nil and the drain
    # ends). The drain flags are mutex-guarded; a full batch sets
    # `LAST_DRAIN_WAS_FULL` so the next drain is due at once, a shorter drain —
    # even an empty one — clears it and the idle interval takes over. With N
    # worker threads, N rows run at once (one per worker thread) and a drain
    # processes up to `BATCH_SIZE` rows per worker thread; a job still marked
    # `running` after `ORPHANED_AFTER` is recorded failed and never returned
    # to the queue.
    #
    # @return [Integer] the number of rows this drain ran
    def self.drain
      DRAIN_FLAGS_LOCK.synchronize { LAST_DRAIN_AT[0] = Time.now.to_i }
      now = Time.now.utc
      release_orphaned!(now)
      processed = 0
      while processed < BATCH_SIZE
        row = Snails::Queue::Job.claim_due_row(now)
        break if row.nil?
        job = job_from_claimed_row(row)
        perform_claimed(job) unless job.nil?
        processed = processed + 1
      end
      DRAIN_FLAGS_LOCK.synchronize { LAST_DRAIN_WAS_FULL[0] = processed >= BATCH_SIZE }
      processed
    end

    # Run one claimed row and record the outcome on it: the stored name
    # resolves to a class (`Object.const_get`) whose class-side
    # `perform` receives the decoded payload (nil when none).
    #
    # A delivery failure — the name has no class here, or the payload JSON
    # could not be decoded — is not a job failure. A name with no class means
    # the row came from a release this binary does not carry: the row was
    # written by a process that has the handler, and this process may be the
    # container being replaced. The row goes back to pending with a growing
    # delay so a process that can execute it claims it; the reason stays on
    # the row. A resolving name whose body raises becomes a `job.failed`
    # record and lands on the row as `failed` with the exception's class and
    # message; job bodies have no retries, so the recorded row is the whole
    # story. Control and fatal exceptions leave the boundary and are not
    # recorded as job failures.
    #
    # The job's `snails.db_ms` is the DB time between `begin_job` and the
    # record; it includes the queue's own mark SQL and any DB work the body
    # did. The batch claim runs before `begin_job`, so it stays outside the
    # per-job window.
    def self.perform_claimed(job)
      name = job.name
      Snails::Logger::Context.begin_job(name, job.id, job.attempts)
      started = Time.now
      wait_ms = Trace.queue_wait_ms(job.scheduled_at, job.created_at, started)
      handler = nil
      begin
        Trace.perform(name, job.id, job.attempts, wait_ms, job.metadata) do |span|
          begin
            handler = Object.const_get(name)
          rescue NameError => failure
            Trace.record_failure(span, failure)
            record_delivery_failure(job.id, name, job.attempts,
                                    handler_not_found_error(name), started, failure)
          end
          if !handler.nil?
            Snails.logger.debug("job " + name + " started", event: "job.started")
            handler.perform(job.payload)
          end
        end
        if !handler.nil?
          Snails::Queue::Job.mark_succeeded!(job.id, Time.now.utc)
          log_job_finished(name, started)
        end
      rescue Exception => failure
        raise if Snails::ErrorBoundary.fatal?(failure)
        begin
          Snails::Queue::Job.mark_failed!(job.id, failure.class.to_s + ": " + failure.message, Time.now.utc)
        ensure
          log_job_failed(name, started, failure)
        end
      ensure
        Snails::Logger::Context.end_job
      end
    end

    # Decode the raw claim row's metadata. The JSON codec normally decodes it
    # when building a Job, but the payload-unreadable path still works from the
    # raw row. Bad metadata is treated as absent so a tracing defect does not
    # hide the delivery failure.
    def self.metadata_from_row(row)
      value = row["metadata"]
      return nil if value.nil?

      Sqlx::Json.decode(value)
    rescue ArgumentError
      nil
    end

    # Build the Job record from one claimed row. A payload JSON that cannot be
    # decoded is a delivery failure: the row is running, the body never ran,
    # and the id, name, and attempts are still in hand. The row returns to
    # pending (or becomes the dead letter at the attempt limit) with the
    # reason. A row load error other than a payload decode failure — for
    # example a model declaration error — is a framework bug and raises: it
    # leaves this method, and the drain boundary records it.
    def self.job_from_claimed_row(row)
      payload = row["payload"]
      begin
        Sqlx::Json.decode(payload.to_s) unless payload.nil?
      rescue ArgumentError => failure
        name = row["name"].to_s
        Snails::Logger::Context.begin_job(name, row["id"], row["attempts"])
        begin
          Trace.perform(name, row["id"], row["attempts"], nil, metadata_from_row(row)) do |span|
            Trace.record_failure(span, failure)
            record_delivery_failure(row["id"], name, row["attempts"],
                                    payload_unreadable_error(failure), Time.now, failure)
            nil
          end
        ensure
          Snails::Logger::Context.end_job
        end
        return nil
      end
      Snails::Queue::Job.from_row(row)
    end

    # A delivery failure is not the job's failure. The row goes back to
    # pending with a growing delay so a process that can execute it claims it.
    # `attempts` already includes this claim, so the same count is the attempt
    # limit. A row still failing at the limit becomes a failed row with the
    # reason — the dead letter.
    def self.record_delivery_failure(id, name, attempts, error, started, failure)
      now = Time.now.utc
      if attempts >= DELIVERY_MAX_ATTEMPTS
        Snails::Queue::Job.mark_failed!(id, error, now)
        log_job_failed(name, started, failure)
      else
        Snails::Queue::Job.mark_deferred!(id, now + delivery_delay(attempts, id), error, now)
        log_job_deferred(name, started, failure, error)
      end
    end

    # The wait before the next delivery attempt: 30 seconds doubling, capped
    # at 10 minutes, plus a small deterministic offset (jitter) derived from
    # the row id so old workers do not all retry at the same instant.
    def self.delivery_delay(attempts, id)
      wait = DELIVERY_RETRY_SECONDS * (2 ** (attempts - 1))
      wait = DELIVERY_MAX_DELAY_SECONDS if wait > DELIVERY_MAX_DELAY_SECONDS
      wait + (id % 10)
    end

    def self.handler_not_found_error(name)
      "handler_not_found: " + name
    end

    def self.payload_unreadable_error(failure)
      "payload_unreadable: " + failure.class.to_s + ": " + failure.message
    end

    # The finished/failed/deferred records carry the job's context fields, the
    # run's duration, and the DB time accumulated while serving the job —
    # queue bookkeeping included.
    def self.log_job_finished(name, started)
      Snails.logger.info(
        "job " + name + " succeeded",
        event: "job.finished",
        fields: {
          "snails.job.status" => "succeeded",
          "snails.duration_ms" => elapsed_ms(started),
          "snails.db_ms" => Snails::Logger::Context.db_us / 1000.0
        }
      )
    end

    def self.log_job_failed(name, started, failure)
      Snails.logger.error(
        "job " + name + " failed",
        event: "job.failed",
        fields: {
          "snails.job.status" => "failed",
          "snails.duration_ms" => elapsed_ms(started),
          "snails.db_ms" => Snails::Logger::Context.db_us / 1000.0
        },
        exception: failure
      )
    end

    # The delivery deferral record: the row waits in pending for a process
    # that can execute it. The body never started, so this is not
    # `job.started`; the reason is in the row's last_error and in the message.
    def self.log_job_deferred(name, started, failure, error)
      Snails.logger.warn(
        "job " + name + " deferred: " + error,
        event: "job.deferred",
        fields: {
          "snails.job.status" => "pending",
          "snails.duration_ms" => elapsed_ms(started),
          "snails.db_ms" => Snails::Logger::Context.db_us / 1000.0
        },
        exception: failure
      )
    end

    def self.elapsed_ms(started)
      (Time.now - started) * 1000.0
    end

    # Record claims older than the orphan window as failed. The window and
    # the message are adapter policy; the model's `update_all!` performs the
    # status transition. A row is never returned to pending: the original run
    # may still be alive, and a second execution would duplicate its work.
    #
    # @param now [Time] the finish time for the recorded rows
    # @return [Integer] the number of rows recorded as failed
    def self.release_orphaned!(now)
      Snails::Queue::Job.update_all!(
        { status: "running", started_at: { lt: now - ORPHANED_AFTER.to_i } },
        { status: "failed", finished_at: now, last_error: ORPHANED_ERROR, updated_at: now }
      )
    end

    # private on purpose: the drain is this class's own unit — outside
    # callers reach queued jobs through `drain`, never row by row.
    private_class_method :release_orphaned!,
                         :perform_claimed, :job_from_claimed_row, :record_delivery_failure, :delivery_delay,
                         :handler_not_found_error, :payload_unreadable_error,
                         :metadata_from_row, :log_job_finished, :log_job_failed, :log_job_deferred, :elapsed_ms

    # Advisory on this runtime: spinel accepts `private_constant` but does not
    # block an outside read. It marks these as core-internal, not app API.
    private_constant :ORPHANED_AFTER, :ORPHANED_ERROR
  end
end
