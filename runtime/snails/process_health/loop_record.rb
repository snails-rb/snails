# The loop snapshot rows (`snails_process_loops`): one row per process token
# and loop name, replaced on every heartbeat. The writer converts the
# process-local monotonic ages in `ActiveJob::Health.snapshot` into stored
# wall timestamps so readers can judge them with their own clock.
module Snails
  module ProcessHealth
    class LoopRecord < Sqlx::Base
      COLUMNS = %w[process_token name kind loop_index alive last_beat_at job_name job_id job_started_at restarts].each { |column| define_method(column) { read_attribute(column) } }

      def self.table_name = "snails_process_loops"

      def self.only_columns = COLUMNS.map { |c| c.to_sym }

      # time columns: the last beat and the running job's start.
      def self.datetime_columns = %w[last_beat_at job_started_at]

      # the stored 1/0 alive flag reads back as a boolean
      def self.boolean_columns = %w[alive]

      # replace the whole loop snapshot for one process token. The caller
      # wraps this and the process upsert in one transaction; a snapshot with
      # no loops clears the old rows.
      #
      # @param process_token [String] the process row token
      # @param loops [Array[Hash{String => Object}]] the `loops` array from
      #   `ActiveJob::Health.snapshot`
      # @param now [Time] the stored wall time the ages are mapped from
      # @return [void]
      # @raise [ArgumentError] a non-String token, non-Array loops, or non-Time now
      def self.replace_for_process!(process_token, loops, now)
        if !process_token.is_a?(String) || process_token.empty?
          raise ArgumentError, "process health loop process_token must be a non-empty String, got " + process_token.inspect
        end
        if !loops.is_a?(Array)
          raise ArgumentError, "process health loops must be an Array, got " + loops.inspect
        end
        if !now.is_a?(Time)
          raise ArgumentError, "process health loop now must be a Time, got " + now.inspect
        end
        Sqlx::Database.exec_write(
          "DELETE FROM " + table_name + " WHERE process_token = ?",
          [ process_token ]
        )
        loops.each do |entry|
          insert_snapshot_loop(process_token, entry, now)
        end
      end

      # insert a loop row from one snapshot entry. Caller validates the shape
      # through replace_for_process!; the age conversion uses Time.at so a
      # float age never relies on Time#- with a fractional argument.
      def self.insert_snapshot_loop(process_token, entry, now)
        last_beat_age = entry["last_beat_age"]
        last_beat_at = nil
        if last_beat_age != nil
          last_beat_at = Time.at(now.to_f - last_beat_age.to_f).utc
        end
        job = entry["job"]
        job_name = nil
        job_id = nil
        job_started_at = nil
        if job != nil
          job_name = job["name"]
          job_id = job["id"]
          started_age = job["started_age"]
          if started_age != nil
            job_started_at = Time.at(now.to_f - started_age.to_f).utc
          end
        end
        alive = entry["alive"] == true ? 1 : 0
        Sqlx::Database.exec_write(
          "INSERT INTO " + table_name +
          " (process_token, name, kind, loop_index, alive, last_beat_at, job_name, job_id, job_started_at, restarts)" +
          " VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
          [ process_token, entry["name"], entry["kind"], entry["index"], alive,
            last_beat_at, job_name, job_id, job_started_at, entry["restarts"] ]
        )
      end

      private_class_method :insert_snapshot_loop
    end
  end
end
