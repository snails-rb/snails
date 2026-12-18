# The single heartbeat recorder for a process: it registers this process's
# token once and writes the `ActiveJob::Health` snapshot to the process
# registry on a schedule. One recorder per process keeps the write cadence
# independent of the job loops and gives the deployment a single writer
# owner for the process row.
module Snails
  module ProcessHealth
    module Recorder
      # wall-clock poll step when the recorder sleeps between heartbeats
      THREAD_STEP_SECONDS = 0.2

      # recorder state — the same process-wide array form the job loops use,
      # so the contract tests can clear one case's state without a reset API
      ROLE = [ nil ]
      HOSTNAME = [ nil ]
      STATUS = [ "running" ]
      THREAD = [ nil ]
      STOP_REQUESTED = [ false ]
      WRITE_LOCK = Mutex.new

      # register the process row and its first loop snapshot without starting
      # the background thread. The caller keeps the returned state in this
      # process; a second registration in the same process is rejected.
      #
      # @param role [String] the process role — `worker` today
      # @param hostname [String, nil] the host name when known
      # @param now [Time] the stored registration time
      # @return [void]
      # @raise [ArgumentError] a bad role/hostname/time, or a second registration
      # @raise [RuntimeError] the process health tables are missing or unreadable
      def self.register(role:, hostname: nil, now: Time.now.utc)
        validate_role(role)
        validate_hostname(hostname)
        validate_now(now)
        if ROLE[0] != nil || THREAD[0] != nil
          raise ArgumentError, "process health recorder is already registered"
        end
        check_schema!
        ROLE[0] = role
        HOSTNAME[0] = hostname
        STATUS[0] = STATUS_RUNNING
        STOP_REQUESTED[0] = false
        begin
          WRITE_LOCK.synchronize do
            write_snapshot(STATUS_RUNNING, now, ActiveJob::Health.snapshot, nil)
          end
        rescue Exception => failure
          ROLE[0] = nil
          HOSTNAME[0] = nil
          STATUS[0] = STATUS_RUNNING
          raise
        end
      end

      # register this process and start its one background heartbeat thread.
      # The initial row is written synchronously so a missing schema fails the
      # boot with the migration guide instead of leaving a silent worker.
      #
      # @param role [String] the process role — `worker` today
      # @param hostname [String, nil] the host name when known
      # @param interval [Float | Integer] positive seconds between heartbeats
      # @return [void]
      # @raise [ArgumentError] a bad role/hostname/interval, or a second recorder
      # @raise [RuntimeError] the process health tables are missing or unreadable
      def self.start(role:, hostname: nil, interval: DEFAULT_HEARTBEAT_INTERVAL)
        validate_interval(interval)
        register(role: role, hostname: hostname)
        every = interval.to_f
        tick = every < THREAD_STEP_SECONDS ? every : THREAD_STEP_SECONDS
        thread = Thread.new(every, tick) do |every_seconds, tick_seconds|
          elapsed = 0.0
          while !STOP_REQUESTED[0]
            sleep(tick_seconds)
            break if STOP_REQUESTED[0]
            elapsed = elapsed + tick_seconds
            if elapsed >= every_seconds
              begin
                heartbeat
              rescue Exception => failure
                raise if Snails::ErrorBoundary.fatal?(failure)
                Snails.logger.report_local(:error, "process health heartbeat failed: " + failure.class.to_s + ": " + failure.message)
              end
              elapsed = 0.0
            end
          end
        end
        THREAD[0] = thread
      end

      # write the current loop snapshot and advance the process heartbeat
      # under the current lifecycle status.
      #
      # @param now [Time] the stored heartbeat time
      # @return [void]
      # @raise [ArgumentError] not registered, stopped, or a bad time
      def self.heartbeat(now = Time.now.utc)
        validate_now(now)
        WRITE_LOCK.synchronize do
          if ROLE[0] == nil
            raise ArgumentError, "process health recorder is not registered"
          end
          if STATUS[0] == STATUS_STOPPED
            raise ArgumentError, "process health recorder is stopped"
          end
          write_snapshot(STATUS[0], now, ActiveJob::Health.snapshot, nil)
        end
      end

      # mark the process stopping while its loops finish their current unit;
      # the background writer keeps heartbeating with the stopping status.
      #
      # @param now [Time] the stored heartbeat time
      # @return [void]
      # @raise [ArgumentError] not registered, stopped, or a bad time
      def self.mark_stopping(now = Time.now.utc)
        validate_now(now)
        WRITE_LOCK.synchronize do
          if ROLE[0] == nil
            raise ArgumentError, "process health recorder is not registered"
          end
          if STATUS[0] == STATUS_STOPPED
            raise ArgumentError, "process health recorder is stopped"
          end
          STATUS[0] = STATUS_STOPPING
          write_snapshot(STATUS_STOPPING, now, ActiveJob::Health.snapshot, nil)
        end
      end

      # stop the background writer and write the final stopped row with
      # `stopped_at` set. Call after the process's loops have ended so the
      # final snapshot names them stopped.
      #
      # @param now [Time] the stop time stored on the row
      # @return [void]
      # @raise [ArgumentError] not registered or a bad time
      def self.stop(now = Time.now.utc)
        validate_now(now)
        if ROLE[0] == nil
          raise ArgumentError, "process health recorder is not registered"
        end
        STOP_REQUESTED[0] = true
        thread = THREAD[0]
        if thread != nil
          thread.join
          THREAD[0] = nil
        end
        WRITE_LOCK.synchronize do
          STATUS[0] = STATUS_STOPPED
          write_snapshot(STATUS_STOPPED, now, ActiveJob::Health.snapshot, now)
        end
      end

      # private on purpose: these serve the recorder lifecycle and snapshot
      # persistence.
      def self.validate_role(role)
        if !role.is_a?(String) || role.empty?
          raise ArgumentError, "process health recorder role must be a non-empty String, got " + role.inspect
        end
      end

      def self.validate_hostname(hostname)
        if !hostname.nil? && (!hostname.is_a?(String) || hostname.empty?)
          raise ArgumentError, "process health recorder hostname must be a non-empty String or nil, got " + hostname.inspect
        end
      end

      def self.validate_now(now)
        if !now.is_a?(Time)
          raise ArgumentError, "process health recorder now must be a Time, got " + now.inspect
        end
      end

      def self.validate_interval(interval)
        if !interval.is_a?(Numeric) || interval <= 0
          raise ArgumentError, "process health recorder interval must be positive seconds, got " + interval.inspect
        end
      end

      def self.check_schema!
        Sqlx::Database.with_connection do
          begin
            Sqlx::Base.rows_by_sql("SELECT 1 AS one FROM " + ProcessRecord.table_name + " WHERE 1 = 0")
            Sqlx::Base.rows_by_sql("SELECT 1 AS one FROM " + LoopRecord.table_name + " WHERE 1 = 0")
          rescue Exception => failure
            raise if Snails::ErrorBoundary.fatal?(failure)
            raise RuntimeError, "process health tables are missing or unreadable — run snails generate process_health (if not generated) and snails migrate apply: " +
                                failure.class.to_s + ": " + failure.message
          end
        end
      end

      def self.write_snapshot(status, now, snapshot, stopped_at)
        token = snapshot["process_token"]
        loops = snapshot["loops"]
        Sqlx::Database.with_connection do
          Sqlx::Base.transaction do
            ProcessRecord.upsert!(token, ROLE[0], Process.pid, HOSTNAME[0], status, now, stopped_at)
            LoopRecord.replace_for_process!(token, loops, now)
          end
        end
      end

      private_class_method :validate_role, :validate_hostname, :validate_now,
                           :validate_interval, :check_schema!, :write_snapshot
    end
  end
end
