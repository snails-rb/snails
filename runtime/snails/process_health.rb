# Entry index for process health persistence: the process registry row model,
# its loop snapshot rows, the single heartbeat recorder, and the retention
# job. The `all` and `worker` profiles load this slice after SQLx and ActiveJob
# are available.
require_relative "process_health/process_record"
require_relative "process_health/loop_record"
require_relative "process_health/recorder"
require_relative "process_health/prune_job"

# Process health persistence — the DB side of the process-local health state
# collected by `ActiveJob::Health`. A process records one row per start token
# and replaces its loop snapshot on each heartbeat; readers judge liveness
# and loop progress against an injected clock.
module Snails
  module ProcessHealth
    # lifecycle status stored on the process row
    STATUS_RUNNING = "running"
    STATUS_STOPPING = "stopping"
    STATUS_STOPPED = "stopped"

    # process-level state that only exists after a heartbeat stops
    STATE_STALE = "stale"

    # seconds between recorder heartbeats
    DEFAULT_HEARTBEAT_INTERVAL = 10.0

    # seconds without a heartbeat before a non-stopped process is stale
    DEFAULT_STALE_AFTER = 60.0

    # Build the detached operator view of every registered process and its
    # loops at `now`. A stopped process reports stopped; a non-stopped
    # process with an old heartbeat reports stale; otherwise the process
    # state is busy when any loop is running a job, stuck when any loop is
    # stuck or stopped, and idle otherwise. Loop states follow the same
    # clock-injected rules as the in-memory snapshot.
    #
    # @param now [Time] the clock reading elapsed ages are measured against
    # @param stale_after [Float | Integer] positive seconds without a
    #   heartbeat before a live process reports stale
    # @param loop_stuck_after [Float | Integer] positive seconds without a
    #   beat or running job before a live loop reports stuck
    # @return [Array[Hash{String => Object}]] one detached hash per process
    # @raise [ArgumentError] a non-Time clock, or a non-positive threshold
    def self.report(now = Time.now.utc, stale_after: DEFAULT_STALE_AFTER, loop_stuck_after: ActiveJob::Health::DEFAULT_STUCK_AFTER)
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
      loop_rows = LoopRecord.find_by_sql(
        "SELECT " + LoopRecord.projection + " FROM " + LoopRecord.table_name +
        ' ORDER BY "process_token", "kind", "loop_index"'
      )
      groups = {}
      loop_rows.each do |loop_row|
        list = groups[loop_row.process_token]
        if list == nil
          list = []
          groups[loop_row.process_token] = list
        end
        list << loop_row
      end
      out = []
      process_rows.each do |process|
        token = process.process_token
        heartbeat_age = now - process.heartbeat_at
        loop_views = []
        any_busy = false
        any_stuck = false
        entries = groups[token]
        if entries != nil
          entries.each do |loop_row|
            view = loop_view(loop_row, now, loop_stuck_after)
            loop_views << view
            if view["state"] == ActiveJob::Health::STATE_BUSY
              any_busy = true
            elsif view["state"] == ActiveJob::Health::STATE_STUCK || view["state"] == ActiveJob::Health::STATE_STOPPED
              any_stuck = true
            end
          end
        end
        state = ActiveJob::Health::STATE_IDLE
        if process.status == STATUS_STOPPED
          state = ActiveJob::Health::STATE_STOPPED
        elsif heartbeat_age >= stale_after
          state = STATE_STALE
        elsif any_busy
          state = ActiveJob::Health::STATE_BUSY
        elsif any_stuck
          state = ActiveJob::Health::STATE_STUCK
        end
        out << {
          "process_token" => token, "role" => process.role, "pid" => process.pid,
          "hostname" => process.hostname, "status" => process.status,
          "state" => state, "heartbeat_age" => heartbeat_age,
          "loops" => loop_views
        }
      end
      out
    end

    # project one loop row into the same shape as the in-memory snapshot.
    def self.loop_view(loop_row, now, loop_stuck_after)
      alive = loop_row.alive == true
      last_beat_age = nil
      if loop_row.last_beat_at != nil
        last_beat_age = now - loop_row.last_beat_at
      end
      job_view = nil
      if loop_row.job_started_at != nil
        job_view = {
          "name" => loop_row.job_name, "id" => loop_row.job_id,
          "started_age" => now - loop_row.job_started_at
        }
      end
      state = ActiveJob::Health::STATE_STOPPED
      if alive
        if job_view != nil
          state = ActiveJob::Health::STATE_BUSY
        elsif last_beat_age == nil || last_beat_age >= loop_stuck_after
          state = ActiveJob::Health::STATE_STUCK
        else
          state = ActiveJob::Health::STATE_IDLE
        end
      end
      {
        "name" => loop_row.name, "kind" => loop_row.kind, "index" => loop_row.loop_index,
        "alive" => alive, "last_beat_age" => last_beat_age, "state" => state,
        "job" => job_view, "restarts" => loop_row.restarts
      }
    end

    private_class_method :loop_view
  end
end
