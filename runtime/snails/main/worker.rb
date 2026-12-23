# Worker process entry — configure the database, register the executor, and
# supervise the job loops until the process is asked to stop. Loaded by
# `runtime/boot/worker.rb` instead of the server entry (`main/server.rb` +
# `main/dispatch.rb`); this process never listens, so a claimed job cannot
# stall HTTP serving in another process.
#
# The entry lives under `Snails::Main::Worker` instead of `Snails::Main`: both
# targets share `config/environment.rb`, so a server-entry `Snails::Main`
# override must not replace the worker's `start`. Worker-specific overrides
# reopen `Snails::Main::Worker` in `config/environment.rb`; the shared
# database configuration stays on `Snails::Main.configure_database!`.
#
# Shutdown uses the runtime's term handlers installed right below: the
# handler only records the request, and this loop polls it once a second —
# the same cadence the server's accept loop uses. A stop request ends each
# loop after the unit it is running, so a claimed job finishes before the
# process exits; the container's stop grace bounds a job that runs longer.
module Snails
  module Main
    module Worker
      # run the worker process until a stop signal or a dead loop ends it. The
      # only option is `--help`; anything else fails before any loop starts. A
      # dead loop is a failed process, not a quiet one: the entry logs the stop
      # and exits non-zero so the container restart policy brings the worker
      # back instead of leaving a process that looks alive and drains nothing.
      #
      # @return [void]
      # @raise [ArgumentError] `WORKER_CONCURRENCY` is below one
      def self.start
        if ARGV.length == 1 && (ARGV[0] == "--help" || ARGV[0] == "-h")
          puts "usage: " + $PROGRAM_NAME + " [options]"
          puts ""
          puts "  -h, --help       show this help and exit"
          puts ""
          puts "Worker threads per process: WORKER_CONCURRENCY env (default 1)"
          exit(0)
        end
        if ARGV.length > 0
          $stderr.puts "unknown option: " + ARGV[0] + " (try --help)"
          exit(1)
        end
        worker_concurrency = ActiveJob::Launcher.concurrency
        if worker_concurrency < 1
          raise ArgumentError, "worker process requires WORKER_CONCURRENCY of 1 or more, got " + worker_concurrency.to_s + " — zero is the server binary's producer-only mode"
        end
        Snails::Main.configure_database!
        Sqlx::Database.require_leases!
        ActiveJob.register_executor
        Tep::Sock.sphttp_install_term_handlers
        threads = ActiveJob::Launcher.start
        Snails.metrics.start_worker_reporter(role: "worker")
        Snails.logger.info(
          "worker process started",
          event: "process.started",
          fields: {
            "snails.role" => "worker",
            "snails.queue_adapter" => ActiveJob.queue_adapter.to_s,
            "snails.worker_concurrency" => worker_concurrency,
            "snails.db_adapter" => Sqlx.adapter_name
          }.merge(Snails::OTLP::Protocol.fields)
        )
        while true
          if Tep::Sock.sphttp_shutdown_requested != 0
            ActiveJob::Launcher.request_stop
            threads.each do |thread|
              thread.join
            end
            Snails.metrics.stop_worker_reporter
            flush_outputs
            exit(0)
          end
          index = 0
          threads.each do |thread|
            if !thread.alive?
              Snails.logger.error(
                "worker process stopped",
                event: "process.stopped",
                fields: { "pid" => Process.pid, "snails.loop_role" => (index == 0 ? "scheduler" : "worker") }
              )
              flush_outputs
              exit(1)
            end
            index = index + 1
          end
          sleep(1)
        end
      end

      # The scheduler stops before the process exits, so the periodic flush
      # cannot send the records and spans buffered since its last pass
      # (including the loop-stopped record); hand them over before leaving.
      def self.flush_outputs
        Snails.logger.flush
        Snails.tracer.flush
      end

      private_class_method :flush_outputs
    end
  end
end
