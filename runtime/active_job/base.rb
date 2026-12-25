# The job API: class-oriented enqueue and schedule, the queue adapter
# setting, and `recurring`. `perform` runs on the job class, never an instance;
# a stored name must resolve through `Object.const_get`. Adapter names must
# stay unique program-wide, adapters must serialize their own mutable state,
# and each job body runs inside `ActiveJob::Execution.run` so the logger
# context and process health track it.
require "json"

module ActiveJob
  # the enqueue entry: the job class is the argument (its `job_name` keys the
  # entry) and the work derives from the class — one call form,
  # `perform(payload)`, so a payload-less job still declares the parameter and
  # ignores it.
  #
  # The proc is what keeps the in-memory queue expressible on a
  # target with one element type per container — every entry is
  # `() -> void` whatever it closed over, so jobs of any arity share one
  # Array. The selected adapter takes it from here: `ProcessQueue` keeps
  # the proc; a database-backed adapter stores the name and payload and
  # ignores the proc; the drain resolves them itself (`Object.const_get`).
  # With an executor registered the work is queued and this returns
  # immediately; with none it runs at the call site. A bounded adapter may
  # refuse the enqueue when its queue is full (the process queue drops the
  # new job and reports locally) — a request path must not assume every
  # enqueue became queued work.
  #
  # @param job_class [Class] the job class — `job_name` + `perform(data)`
  # @param payload [Object, nil] the serializable arguments for a
  #   serializing adapter — a JSON value, or nil for a payload-less job
  # @return [void]
  # @example
  #   class NotifyJob < ActiveJob::Base
  #     def self.perform(data)
  #       id = data["id"]
  #       ...
  #     end
  #   end
  #
  #   ActiveJob.enqueue(NotifyJob, { "id" => 42 })
  def self.enqueue(job_class, payload = nil)
    work = -> { job_class.perform(payload) }
    if executor_registered
      Trace.publish(job_class.job_name) do
        queue_adapter.enqueue(job_class.job_name, work, payload)
      end
    else
      work.call
    end
  end

  # enqueue a delayed one-off run: the same class-oriented enqueue as
  # `enqueue`, but the work waits until `at` (`Time`) instead of running at the
  # next drain. The adapter stores the run time (`enqueue_at`), and a drain runs
  # the job once the clock passes it. With no executor registered this raises: a
  # schedule needs one, and running it at the call site would ignore the delay —
  # the same silent-loss rule `enqueue` follows, kept strict here.
  #
  # `at` carries its own contract: the typed Time parameter refuses a non-Time
  # argument at the build or the call boundary (the ext layer reopens
  # Time — ext/time.rb), so no in-body guard stands here.
  #
  # @param job_class [Class] the job class — `job_name` + `perform(data)`
  # @param at [Time] the run time
  # @param payload [Object, nil] the serializable arguments for a
  #   serializing adapter — a JSON value, or nil for a payload-less job
  # @return [void]
  # @raise [RuntimeError] no executor is registered — a schedule needs one
  # @example
  #   ActiveJob.schedule(NotifyJob, Time.now + 900, { "id" => 42 })
  def self.schedule(job_class, at, payload = nil)
    Trace.publish(job_class.job_name) do
      if executor_registered
        queue_adapter.enqueue_at(job_class.job_name, -> { job_class.perform(payload) }, payload, at)
      else
        raise "schedule needs a worker loop — a scheduled job with none would be silently lost"
      end
    end
  end

  # The queue adapter setting: the selected adapter class, empty for the
  # default (`ProcessQueue`). The app selects one at boot, before the server
  # starts, with `queue_adapter=` — any class carrying the adapter interface
  # (the file header).
  QUEUE_ADAPTER = []

  # the adapter class every enqueue and drain goes through: the selected one,
  # or `ProcessQueue` when none was selected.
  #
  # @return [Class] the selected adapter class
  def self.queue_adapter
    if QUEUE_ADAPTER.empty?
      ProcessQueue
    else
      QUEUE_ADAPTER[0]
    end
  end

  # select a queue adapter. Any class is taken: the interface is the contract
  # (see the file header), and the setter's job is the swap, not a registry — an
  # allowlist would turn every new adapter into a core change. A typo'd constant
  # fails at compile/load; a class missing the interface raises at its first
  # dispatch.
  #
  # @param adapter [Class] an adapter class — `ProcessQueue` or an app's own
  # @return [void]
  def self.queue_adapter=(adapter)
    QUEUE_ADAPTER.clear
    QUEUE_ADAPTER << adapter
  end

  # The executor registry: one entry per registration — the array's
  # length is the whole "an executor exists in this process" flag
  # `executor_registered` reads.
  EXECUTORS = []

  # whether an executor exists in this process: `enqueue` queues only while this
  # answers true and runs the job at the call site otherwise, because a job
  # nobody drains would be silently lost.
  #
  # @return [Boolean] true when an executor is registered
  def self.executor_registered
    EXECUTORS.length > 0
  end

  # declare that an executor exists in this process; `enqueue` queues only after
  # this. The server and worker entries call it once at boot, so the switch is
  # one-way: there is no unregister. In a producer-only server process the
  # executor is registered but no drain loop runs — the jobs wait in the
  # serializing adapter for a worker process to claim them.
  #
  # @return [void]
  def self.register_executor
    EXECUTORS << "1"
  end

  # The recurring registrations, one Hash per entry (the `PERIODIC` entry form) —
  # `recurring` appends here and the periodic callback carries the entry, so
  # the registry is what boot-time introspection and the contract tests read.
  RECURRING = []

  # one call declares a job that runs on a recurrence: an interval in seconds,
  # or a cron expression passed as `schedule:`. Exactly one of the two is
  # required; both or neither raise when the schedule is declared. The class
  # carries the job contract (`Base`) — `job_name` (the key) and a class-side
  # `perform` — and the registration wires the periodic callback (the
  # scheduler's registry). Each run enqueues the job with the occurrence time as
  # `scheduled_at`; `enqueue_once` must treat a second enqueue for the same
  # (name, scheduled_at) as a no-op, so several server processes running the
  # same callback still run the job once. There is no handler catalog: a
  # cross-process drain resolves the stored name itself — `Object.const_get` —
  # so the registration's class is what must be compiled in. The job body runs
  # as a zero-argument proc (an in-memory adapter runs it as the job). Call
  # it after the adapter is selected. Times are UTC: the interval grid is based
  # on epoch seconds, and a cron expression is evaluated in UTC. A new
  # registration starts at the next occurrence: an occurrence that passed while
  # no process was alive is not caught up. One job name registers once: a second
  # call for the same `job_name` raises, whatever its expression, because the
  # name is the key every adapter and the occurrence table deduplicate on. For
  # several runs a day, put them in one cron expression (`0 6,18 * * *`). This
  # check runs at declaration and therefore applies to every adapter; the
  # adapter's own occurrence key remains the cross-process guard.
  #
  # @param job_class [Class] the job class — `job_name` + class-side `perform`
  # @param interval [Integer, Snails::Duration, nil] seconds between runs, or nil
  #   when `schedule:` is given
  # @param schedule [String, nil] a five-field cron expression in UTC, or nil
  #   when `interval` is given
  # @return [void]
  # @raise [ArgumentError] both forms or neither, a non-positive interval, an
  #   expression the cron grammar rejects, or a second registration for the
  #   same `job_name`
  # @example
  #   ActiveJob.recurring(CleanupJob, 5.minutes)
  #   ActiveJob.recurring(PruneRollupJob, schedule: "0 6 * * *")
  def self.recurring(job_class, interval = nil, schedule: nil)
    if interval != nil && schedule != nil
      raise ArgumentError, "recurring takes an interval in seconds or a schedule: cron expression, not both"
    end
    if interval == nil && schedule == nil
      raise ArgumentError, "recurring needs an interval in seconds or a schedule: cron expression"
    end
    if interval.is_a?(Snails::Duration)
      interval = interval.to_i
    end
    name = job_class.job_name
    # One registration per name: the name is the dispatch key the adapters and
    # the occurrence table deduplicate on, so a second call is a declaration
    # mistake rather than a second schedule. Check before any registry write so
    # the rejected call leaves no entry behind.
    RECURRING.each do |existing|
      if existing["name"] == name
        raise ArgumentError, "recurring is already registered for " + name +
                             "; one job registers one recurrence (use a single cron expression for several times)"
      end
    end
    entry = { "name" => name, "interval" => nil, "cron" => nil, "work" => -> { job_class.perform(nil) } }
    # Register the callback first: a rejected recurrence must not leave a
    # half-registered RECURRING entry.
    if schedule != nil
      cron = Snails::Cron.parse(schedule)
      entry["cron"] = cron
      Scheduler.register_cron(cron, ->(occurrence) { enqueue_recurring(entry, occurrence) })
    else
      entry["interval"] = interval
      Scheduler.register_interval(interval, ->(occurrence) { enqueue_recurring(entry, occurrence) })
    end
    RECURRING << entry
  end

  # Emit the registered recurring schedules as one `job.declared` record.
  # The job loops call this once when they start; an app does not call it.
  # The record is the process's complete declaration: an empty list means
  # the process declared no recurring jobs. Interval values are seconds and
  # cron values are canonical five-field UTC expressions.
  #
  # @api internal
  # @return [void]
  def self.log_recurring_declarations
    schedules = []
    RECURRING.each do |entry|
      if entry["interval"] != nil
        schedules << { "name" => entry["name"], "interval" => entry["interval"] }
      else
        schedules << { "name" => entry["name"], "cron" => entry["cron"].expression }
      end
    end
    Snails.logger.info(
      "recurring jobs declared: " + schedules.length.to_s,
      event: "job.declared",
      fields: { "snails.job.schedules" => JSON.generate(schedules) }
    )
  end

  # the occurrence time of the interval form: `now` floored to the interval, as
  # a Time. Every process computing it inside the same interval window agrees,
  # which is what lets the adapter's unique key drop repeated enqueues.
  #
  # @param interval [Integer] seconds per interval
  # @param now [Time] the clock to floor
  # @return [Time] the interval window's start
  def self.scheduled_at_for(interval, now = Time.now.utc)
    now_seconds = now.to_i
    Time.at(now_seconds - (now_seconds % interval)).utc
  end

  # one run of a recurring job: with an executor registered the enqueue goes
  # through the adapter with the occurrence the scheduler computed; with none
  # the body runs at the call site, the `enqueue` rule (a queue nobody drains is
  # a silent loss). The occurrence is the value the scheduler's check used, so
  # the enqueue key and the check cannot disagree, even on an injected clock.
  #
  # Private on purpose: `recurring` is the public declaration; this run
  # helper is free to change without notice.
  def self.enqueue_recurring(entry, occurrence)
    if executor_registered
      Trace.publish(entry["name"]) do
        queue_adapter.enqueue_once(entry["name"], entry["work"], nil, Time.at(occurrence).utc)
      end
    else
      entry["work"].call
    end
  end

  private_class_method :enqueue_recurring

  # The job class contract — the members every dispatch path reads: `recurring`
  # calls `job_name` to key the registration, the adapter's handler catalog is
  # keyed by the same name, and the body runs as `job_class.perform(data)` — a
  # class method; this runtime never instantiates a job. `data` is the decoded
  # payload (nil when none). The base implements `job_name` (the class name);
  # the method bodies stay raising stubs (the `Sqlx::Base` pattern). A job that
  # forgot a body raises with the contract named, wherever it was driven from.
  class Base
    # the key the job registers and is dispatched under: the recurring
    # registration's name, the adapter's handler catalog entry, and the name
    # a database-backed drain resolves back to the class all use it. The base
    # derives it from the class name (`name`); a job overrides this method when
    # the key must differ — for cross-process dispatch the key must stay a
    # constant path (`Object.const_get` resolves it on the database-backed
    # drain).
    #
    # @return [String] the job's name — the class name by default; not
    #   input, and not validated: a name no constant carries is a lookup
    #   miss at dispatch
    # @example derived — the class name is the key, nothing to declare
    #   class CleanupJob < ActiveJob::Base
    #   end
    # @example override — the key differs from the class name
    #   def self.job_name = "nightly-cleanup"
    def self.job_name
      name
    end

    # the job body, a class method: every runtime-driven path calls it with one
    # argument — `data` is the decoded payload, nil for a payload-less job — so
    # one call form covers both (`recurring`'s callback, `enqueue`, a
    # database-backed drain); a job that takes no arguments still declares the
    # parameter and ignores it. The runtime never instantiates a job. The base
    # raises so a job that forgot the body raises with the contract named
    # instead of a bare `NoMethodError` at its first run.
    #
    # @param data [Object, nil] the decoded payload, nil for a payload-less job
    # @return [void] the body's result is not used
    # @raise [NotImplementedError] on the base — the subclass has not
    #   overridden it
    # @example
    #   def self.perform(data)
    #     Cleanup.run_once
    #   end
    def self.perform(data)
      raise NotImplementedError, "perform: subclasses must override"
    end
  end
end
