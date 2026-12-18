# The process registry row (`snails_processes`): one row per started process
# token. The process row owns lifecycle status and the heartbeat timestamp;
# loop rows carry the per-loop snapshot. The writer is the only updater of its
# own row.
module Snails
  module ProcessHealth
    class ProcessRecord < Sqlx::Base
      # The projected columns in DDL order; one reader per column.
      COLUMNS = %w[process_token role pid hostname status started_at heartbeat_at stopped_at].each { |column| define_method(column) { read_attribute(column) } }

      def self.table_name = "snails_processes"

      def self.only_columns = COLUMNS.map { |c| c.to_sym }

      # time columns: registration and heartbeat timestamps.
      def self.datetime_columns = %w[started_at heartbeat_at stopped_at]

      # insert a process row or refresh the heartbeat of the same token.
      # `started_at` stays the first write; role, pid, hostname, status,
      # heartbeat and stop time follow the current snapshot. The upsert keeps
      # the recorder's write idempotent without a second read.
      #
      # @param process_token [String] the start token minted by ActiveJob::Health
      # @param role [String] the process role — `worker` or a future entry role
      # @param pid [Integer] the operating-system process id
      # @param hostname [String, nil] the host name when the deployment fixes one
      # @param status [String] `running`, `stopping`, or `stopped`
      # @param now [Time] the current stored time
      # @param stopped_at [Time, nil] the stop time, set only for a stopped row
      # @return [void]
      # @raise [ArgumentError] an empty token or role, bad pid/status, or bad time
      def self.upsert!(process_token, role, pid, hostname, status, now, stopped_at = nil)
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
        if !stopped_at.nil? && !stopped_at.is_a?(Time)
          raise ArgumentError, "process health stopped_at must be a Time or nil, got " + stopped_at.inspect
        end
        Sqlx::Database.exec_write(
          "INSERT INTO " + table_name +
          " (process_token, role, pid, hostname, status, started_at, heartbeat_at, stopped_at)" +
          " VALUES (?, ?, ?, ?, ?, ?, ?, ?)" +
          " ON CONFLICT (process_token) DO UPDATE SET" +
          " role = excluded.role, pid = excluded.pid, hostname = excluded.hostname," +
          " status = excluded.status, heartbeat_at = excluded.heartbeat_at," +
          " stopped_at = excluded.stopped_at",
          [ process_token, role, pid, hostname, status, now, now, stopped_at ]
        )
      end

      # delete old process rows and their orphaned loop rows in bounded
      # batches. Stopped rows age out by `stopped_at`; rows that never
      # stopped age out by their last heartbeat. The loop sweep follows the
      # process delete in the same transaction so it never leaves a loop row
      # without its process.
      #
      # @param before [Time] the retention cutoff
      # @param limit [Integer] the most process rows one call deletes (positive)
      # @return [Integer] the number of process rows deleted
      # @raise [ArgumentError] a non-Time cutoff or a non-positive limit
      def self.prune_before!(before, limit:)
        if !before.is_a?(Time)
          raise ArgumentError, "process health prune cutoff must be a Time, got " + before.inspect
        end
        if !limit.is_a?(Integer) || limit <= 0
          raise ArgumentError, "process health prune limit must be a positive Integer, got " + limit.inspect
        end
        Sqlx::Base.transaction do
          deleted = Sqlx::Database.exec_write(
            "DELETE FROM " + table_name +
            " WHERE process_token IN (SELECT process_token FROM " + table_name +
            " WHERE (status = ? AND stopped_at IS NOT NULL AND stopped_at < ?)" +
            " OR (status != ? AND heartbeat_at < ?) LIMIT ?)",
            [ STATUS_STOPPED, before, STATUS_STOPPED, before, limit ]
          )["count"]
          Sqlx::Database.exec(
            "DELETE FROM " + LoopRecord.table_name +
            " WHERE process_token NOT IN (SELECT process_token FROM " + table_name + ")"
          )
          deleted
        end
      end
    end
  end
end
