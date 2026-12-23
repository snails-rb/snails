# Persistence entry for ActiveJob health: the DB-backed process row model,
# the heartbeat recorder, the clock-injected report, and the retention job.
# Loaded after SQLx and ActiveJob are available so the models can inherit
# Sqlx::Base; the process-local health state itself lives in health.rb.
require_relative "health/process_record"
require_relative "health/recorder"
require_relative "health/prune_job"

module ActiveJob
  module Health
    # Build the detached operator view of every registered process at `now`.
    # A stopped process reports stopped; a non-stopped process with an old
    # heartbeat reports stale; otherwise the process state is busy when any
    # loop is running a job, stuck when any loop is stuck or stopped, and idle
    # otherwise. Stored loop ages are shifted by the time since the row's
    # heartbeat so thresholds stay measured against the reader's clock.
    #
    # @param now [Time] the clock reading elapsed ages are measured against
    # @param stale_after [Float | Integer] positive seconds without a
    #   heartbeat before a live process reports stale
    # @param loop_stuck_after [Float | Integer] positive seconds without a
    #   beat or running job before a live loop reports stuck
    # @return [Array[Hash{String => Object}]] one detached hash per process
    # @raise [ArgumentError] a non-Time clock, or a non-positive threshold
    def self.report(now = Time.now.utc, stale_after: DEFAULT_STALE_AFTER, loop_stuck_after: DEFAULT_STUCK_AFTER)
      if !now.is_a?(Time)
        raise ArgumentError, "process health report now must be a Time, got " + now.inspect
      end
      if !stale_after.is_a?(Numeric) || stale_after <= 0
        raise ArgumentError, "process health stale_after must be positive seconds, got " + stale_after.inspect
      end
      if !loop_stuck_after.is_a?(Numeric) || loop_stuck_after <= 0
        raise ArgumentError, "process health loop_stuck_after must be positive seconds, got " + loop_stuck_after.inspect
      end
      process_rows = ProcessRecord.find_by_sql(
        "SELECT " + ProcessRecord.projection + " FROM " + ProcessRecord.table_name +
        ' ORDER BY "started_at", "process_token"'
      )
      out = []
      process_rows.each do |process|
        heartbeat_age = now - process.heartbeat_at
        loop_views = []
        any_busy = false
        any_stuck = false
        stored_loops = process.loops
        if stored_loops != nil
          stored_loops.each do |entry|
            view = loop_view(entry, heartbeat_age, loop_stuck_after)
            loop_views << view
            if view["state"] == STATE_BUSY
              any_busy = true
            elsif view["state"] == STATE_STUCK || view["state"] == STATE_STOPPED
              any_stuck = true
            end
          end
        end
        state = STATE_IDLE
        if process.status == STATUS_STOPPED
          state = STATE_STOPPED
        elsif heartbeat_age >= stale_after
          state = STATE_STALE
        elsif any_busy
          state = STATE_BUSY
        elsif any_stuck
          state = STATE_STUCK
        end
        out << {
          "process_token" => process.process_token, "role" => process.role,
          "pid" => process.pid, "hostname" => process.hostname,
          "status" => process.status, "state" => state,
          "heartbeat_age" => heartbeat_age, "loops" => loop_views
        }
      end
      out
    end

    # project one stored loop snapshot entry into the report shape. The
    # stored ages were measured at the row's heartbeat; `elapsed` is the time
    # since that heartbeat, so adding it gives the age at the reader's clock.
    def self.loop_view(entry, elapsed, loop_stuck_after)
      alive = entry["alive"] == true
      last_beat_age = nil
      if entry["last_beat_age"] != nil
        last_beat_age = entry["last_beat_age"] + elapsed
      end
      job_view = nil
      job = entry["job"]
      if job != nil
        job_started_age = nil
        if job["started_age"] != nil
          job_started_age = job["started_age"] + elapsed
        end
        job_view = { "name" => job["name"], "id" => job["id"], "started_age" => job_started_age }
      end
      state = STATE_STOPPED
      if alive
        if job_view != nil
          state = STATE_BUSY
        elsif last_beat_age == nil || last_beat_age >= loop_stuck_after
          state = STATE_STUCK
        else
          state = STATE_IDLE
        end
      end
      {
        "name" => entry["name"], "kind" => entry["kind"], "index" => entry["index"],
        "alive" => alive, "last_beat_age" => last_beat_age, "state" => state,
        "job" => job_view, "restarts" => entry["restarts"]
      }
    end

    private_class_method :loop_view
  end
end
