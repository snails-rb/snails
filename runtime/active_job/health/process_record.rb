# The process registry row (`snails_processes`): one row per started process
# token, with lifecycle status, the heartbeat timestamp, and the loop snapshot
# as JSON. The writer owns its own row; readers decode the snapshot and judge
# it against an injected clock.
module ActiveJob
  module Health
    class ProcessRecord < Sqlx::Base
      # The projected columns in DDL order; one reader per column.
      COLUMNS = %w[process_token role pid hostname status started_at heartbeat_at stopped_at loops].each { |column| define_method(column) { read_attribute(column) } }

      def self.table_name = "snails_processes"

      def self.only_columns = COLUMNS.map { |c| c.to_sym }

      # time columns: registration and heartbeat timestamps.
      def self.datetime_columns = %w[started_at heartbeat_at stopped_at]

      # `loops` stores the loop snapshot array as JSON text so one heartbeat
      # writes one row without a second table or a delete-then-insert pair.
      def self.json_columns = %w[loops]

      # insert a process row or refresh the same token's row. `started_at`
      # stays the first write; role, pid, hostname, status, heartbeat, stop
      # time and loop snapshot follow the current write.
      #
      # @param process_token [String] the start token minted by ActiveJob::Health
      # @param role [String] the process role — `worker` today
      # @param pid [Integer] the operating-system process id
      # @param hostname [String, nil] the host name when the deployment fixes one
      # @param status [String] `running`, `stopping`, or `stopped`
      # @param now [Time] the current stored time
      # @param loops [Array<Hash{String => Object}>] the loop snapshot from
      #   ActiveJob::Health.snapshot
      # @param stopped_at [Time, nil] the stop time, set only for a stopped row
      # @return [void]
      # @raise [ArgumentError] a bad token, role, pid, hostname, status, time,
      #   loops value, or stop time
      def self.upsert!(process_token, role, pid, hostname, status, now, loops, stopped_at = nil)
        if !process_token.is_a?(String) || process_token.empty?
          raise ArgumentError, "process health process_token must be a non-empty String, got " + process_token.inspect
        end
        if !role.is_a?(String) || role.empty?
          raise ArgumentError, "process health role must be a non-empty String, got " + role.inspect
        end
        if !pid.is_a?(Integer) || pid <= 0
          raise ArgumentError, "process health pid must be a positive Integer, got " + pid.inspect
        end
        if !hostname.nil? && !hostname.is_a?(String)
          raise ArgumentError, "process health hostname must be a String or nil, got " + hostname.inspect
        end
        if status != STATUS_RUNNING && status != STATUS_STOPPING && status != STATUS_STOPPED
          raise ArgumentError, "process health status must be running, stopping, or stopped, got " + status.inspect
        end
        if !now.is_a?(Time)
          raise ArgumentError, "process health now must be a Time, got " + now.inspect
        end
        if !loops.is_a?(Array)
          raise ArgumentError, "process health loops must be an Array, got " + loops.inspect
        end
        if !stopped_at.nil? && !stopped_at.is_a?(Time)
          raise ArgumentError, "process health stopped_at must be a Time or nil, got " + stopped_at.inspect
        end
        encoded = Sqlx::Json.encode(loops)
        Sqlx::Database.exec_write(
          "INSERT INTO " + table_name +
          " (process_token, role, pid, hostname, status, started_at, heartbeat_at, stopped_at, loops)" +
          " VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)" +
          " ON CONFLICT (process_token) DO UPDATE SET" +
          " role = excluded.role, pid = excluded.pid, hostname = excluded.hostname," +
          " status = excluded.status, heartbeat_at = excluded.heartbeat_at," +
          " stopped_at = excluded.stopped_at, loops = excluded.loops",
          [ process_token, role, pid, hostname, status, now, now, stopped_at, encoded ]
        )
      end

      # delete old process rows in bounded batches. Stopped rows age out by
      # `stopped_at`; rows that never stopped age out by their last heartbeat.
      #
      # @param before [Time] the retention cutoff
      # @param limit [Integer] the most rows one call deletes (positive)
      # @return [Integer] the number of rows deleted
      # @raise [ArgumentError] a non-Time cutoff or a non-positive limit
      def self.prune_before!(before, limit:)
        if !before.is_a?(Time)
          raise ArgumentError, "process health prune cutoff must be a Time, got " + before.inspect
        end
        if !limit.is_a?(Integer) || limit <= 0
          raise ArgumentError, "process health prune limit must be a positive Integer, got " + limit.inspect
        end
        Sqlx::Database.exec_write(
          "DELETE FROM " + table_name +
          " WHERE process_token IN (SELECT process_token FROM " + table_name +
          " WHERE (status = ? AND stopped_at IS NOT NULL AND stopped_at < ?)" +
          " OR (status != ? AND heartbeat_at < ?) LIMIT ?)",
          [ STATUS_STOPPED, before, STATUS_STOPPED, before, limit ]
        )["count"]
      end
    end
  end
end
