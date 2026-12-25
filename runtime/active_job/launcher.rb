# The job stack's launcher: starts the scheduler loop and N drain loops on
# new threads of this process. The servers call `start` once per server
# process from their connection loop (prefork children included); the worker
# process entry calls it behind its own entry and supervises the returned
# threads.
module ActiveJob
  module Launcher
    # run the scheduler and the drain loops on new threads of this process,
    # registering the logger's and tracer's periodic flushes on that scheduler
    # first (`Snails.logger.register_flush` and
    # `Snails.tracer.register_flush`), then records the recurring job
    # declarations and spawns the loops, so the callbacks exist before the
    # loop iterates the registry. The servers
    # call it once per server process, from their connection loop — after any
    # prefork, so every child drains the queue its requests enqueue to. A thread
    # started before the fork would not exist in the children: fork carries
    # only the forking thread. The scheduler and the drain loops are separate
    # loops so a slow job cannot delay a periodic callback.
    # `WORKER_CONCURRENCY` decides the worker thread count, one by default:
    # throughput and FIFO order stay unchanged unless the app opts in. Zero
    # runs this process as a producer only — the scheduler loop still runs
    # (it enqueues recurrences and flushes the logger and tracer), but no
    # drain loop starts, so a separate worker process owns execution. A
    # producer-only process needs a serializing adapter: jobs on the process
    # queue live in the process that enqueued them and would never drain, so
    # the combination fails here instead of losing jobs silently.
    #
    # @return [Array[Thread]] the loop threads, scheduler first: the worker
    #   process entry supervises them and joins them on shutdown.
    # @raise [ArgumentError] producer-only mode with the process queue adapter
    def self.start
      validate!
      n = concurrency
      Snails.logger.register_flush
      Snails.tracer.register_flush
      ActiveJob.log_recurring_declarations
      Health.register_loop(Health::KIND_SCHEDULER, 0)
      i = 0
      while i < n
        Health.register_loop(Health::KIND_WORKER, i)
        i = i + 1
      end
      threads = []
      threads << Thread.new do
        Health.run_loop(Health::KIND_SCHEDULER, 0) do
          Scheduler.run
        end
      end
      i = 0
      while i < n
        threads << Thread.new(i) do |index|
          Health.run_loop(Health::KIND_WORKER, index) do
            Worker.run
          end
        end
        i = i + 1
      end
      threads
    end

    # Reject a job configuration that would strand work before a process binds
    # a port or writes its startup record. The server and worker entries call
    # this at boot; `start` calls it again as the programmatic guard. Producer-
    # only mode (`WORKER_CONCURRENCY=0`) needs a serializing adapter: jobs on
    # the process queue live in the process that enqueued them and would never
    # drain.
    #
    # @return [void]
    # @raise [ArgumentError] producer-only mode with the process queue adapter,
    #   or a bad WORKER_CONCURRENCY value
    def self.validate!
      n = concurrency
      if n == 0 && ActiveJob.queue_adapter == ProcessQueue
        raise ArgumentError, "WORKER_CONCURRENCY=0 runs this process as a job producer only, which needs a serializing queue adapter (ActiveJob::DatabaseQueue or an app adapter); the process queue lives in one process and its jobs would never drain"
      end
    end

    # ask both loops to end after the unit they are running. The worker
    # process entry calls this on shutdown and then joins the threads
    # `start` returned, so a claimed job finishes before the process exits.
    # The request is one-way: the stop flags never reset, so a loop started
    # afterwards ends immediately. That mirrors executor registration, and
    # spin-test's fresh process per case file is the isolation boundary.
    #
    # @return [void]
    def self.request_stop
      Worker.request_stop
      Scheduler.request_stop
    end

    # How many worker threads `start` runs: `WORKER_CONCURRENCY`, one when it is
    # unset or empty. Zero is producer-only mode (see `start`); a negative or
    # non-integer value fails at boot instead of silently running one worker
    # thread against the app's expectation. Public because
    # `process.started` reports the effective count.
    def self.concurrency
      value = ENV["WORKER_CONCURRENCY"]
      return 1 if value.nil? || value.empty?
      message = "WORKER_CONCURRENCY must be a non-negative integer, got " + value.inspect
      begin
        n = Integer(value)
      rescue ArgumentError
        raise ArgumentError, message
      end
      if n < 0
        raise ArgumentError, message
      end
      n
    end
  end
end
