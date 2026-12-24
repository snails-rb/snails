# frozen_string_literal: true

# The process-wide metrics surface: one transport slot plus the worker-loop
# reporter that turns `ActiveJob::Health.snapshot` into the protocol catalog's
# `snails.job.loop.*` gauges every sixty seconds. The reporter runs on its own
# thread, independent of the job loops, so a long job or a stuck loop keeps
# reporting.
module Snails
  # the process-wide metrics sender and reporter. Memoized so the transport
  # configured in config/environment.rb is visible to the worker entry.
  #
  # @return [Metrics] the shared metrics surface
  def self.metrics
    @metrics ||= Metrics.new
  end

  class Metrics
    # default seconds between worker loop metric batches
    WORKER_INTERVAL_SECONDS = 60.0

    # wall-clock poll step while waiting for the next batch or stop request
    THREAD_STEP_SECONDS = 0.2

    # OTLP scope name for framework worker metrics
    SCOPE_NAME = "snails.metrics"

    def initialize
      @transport = nil
      @thread = nil
      @stop_requested = nil
    end

    # the metrics destination, nil when remote metrics are off.
    #
    # @return [untyped] the current transport
    def transport
      @transport
    end

    # replace the metrics destination. The contract is `send_encoded(body)`
    # with an OTLP metrics JSON body; nil disables remote metrics. The value is
    # checked here so a typo fails where it is written.
    #
    # @param value [untyped] an object answering send_encoded, or nil
    # @raise [ArgumentError] value is neither nil nor transport-like
    # @return [untyped] the assigned transport
    def transport=(value)
      if !value.nil? && !value.respond_to?(:send_encoded)
        raise ArgumentError, "Snails.metrics.transport expects an object answering send_encoded, got " + value.class.name
      end
      @transport = value
    end

    # Start the process's one worker-loop metrics reporter. With no transport
    # configured this is a no-op; a second running reporter is rejected. The
    # first batch is sent immediately by the thread, then every interval.
    #
    # @param role [String] the process role announced as `snails.role` — `worker` or `server`
    # @param interval [Float | Integer] positive seconds between batches
    # @return [void]
    # @raise [ArgumentError] a bad role or interval, or an already running reporter
    def start_worker_reporter(role: "worker", interval: WORKER_INTERVAL_SECONDS)
      if role != "worker" && role != "server"
        raise ArgumentError, "metrics reporter role must be worker or server, got " + role.inspect
      end
      if !interval.is_a?(Numeric) || interval <= 0
        raise ArgumentError, "metrics reporter interval must be positive seconds, got " + interval.inspect
      end
      if @thread != nil
        raise ArgumentError, "worker metrics reporter is already running"
      end
      if @transport.nil?
        return
      end
      every = interval.to_f
      tick = every < THREAD_STEP_SECONDS ? every : THREAD_STEP_SECONDS
      stop_flag = [ false ]
      @stop_requested = stop_flag
      metrics = self
      thread = Thread.new(every, tick) do |every_seconds, tick_seconds|
        elapsed = every_seconds
        while !stop_flag[0]
          if elapsed >= every_seconds
            begin
              metrics.push_worker_snapshot(role)
            rescue Exception => failure
              raise if Snails::ErrorBoundary.fatal?(failure)
              Snails.logger.report_local(:error, "worker metrics push failed: " + failure.class.to_s + ": " + failure.message)
            end
            elapsed = 0.0
          end
          sleep(tick_seconds)
          break if stop_flag[0]
          elapsed = elapsed + tick_seconds
        end
      end
      @thread = thread
    end

    # stop the worker-loop reporter thread and wait for it to leave. Calling
    # stop with no running reporter is a no-op.
    #
    # @return [void]
    def stop_worker_reporter
      stop_flag = @stop_requested
      if !stop_flag.nil?
        stop_flag[0] = true
      end
      thread = @thread
      if thread != nil
        thread.join
        @thread = nil
      end
      @stop_requested = nil
    end

    # build and send one batch from the current health snapshot. A nil
    # transport or an empty loop snapshot sends nothing.
    #
    # @api internal
    # @param role [String] the process role announced as `snails.role`
    # @param now [Time] the point timestamp
    # @return [void]
    def push_worker_snapshot(role = "worker", now = Time.now.utc)
      transport = @transport
      if transport.nil?
        return
      end
      body = self.class.worker_metrics_body(ActiveJob::Health.snapshot, role, now)
      if body.nil?
        return
      end
      transport.send_encoded(body)
    end

    # Build one OTLP metrics body from a health snapshot. The pure transform
    # makes the protocol catalog's worker gauges testable without a socket or
    # a health loop: alive, last_beat.age, busy, and active_job.age (only while
    # busy), each labeled with role, loop kind, and loop index.
    #
    # @api internal
    # @param snapshot [Hash{String => Object}] the `ActiveJob::Health.snapshot` result
    # @param role [String] the process role — `worker` or `server`
    # @param time [Time] the data point timestamp
    # @return [Hash{String => Object}, nil] the OTLP metrics body, nil when there are no loops
    # @raise [ArgumentError] a bad snapshot, role, or time
    def self.worker_metrics_body(snapshot, role = "worker", time = Time.now.utc)
      if !snapshot.is_a?(Hash)
        raise ArgumentError, "worker metrics snapshot must be a Hash, got " + snapshot.class.name
      end
      if role != "worker" && role != "server"
        raise ArgumentError, "metrics reporter role must be worker or server, got " + role.inspect
      end
      if !time.is_a?(Time)
        raise ArgumentError, "worker metrics time must be a Time, got " + time.class.name
      end
      loops = snapshot["loops"]
      if !loops.is_a?(Array)
        raise ArgumentError, "worker metrics snapshot loops must be an Array, got " + loops.class.name
      end
      return nil if loops.empty?
      alive_points = []
      beat_points = []
      busy_points = []
      active_points = []
      loops.each do |entry|
        if !entry.is_a?(Hash)
          raise ArgumentError, "worker metrics loop entries must be Hashes, got " + entry.class.name
        end
        attrs = {
          "snails.role" => role,
          "snails.loop.kind" => entry["kind"],
          "snails.loop.index" => entry["index"]
        }
        alive = entry["alive"] == true
        alive_points << Snails::OTLP::Metrics.point(alive ? 1 : 0, time, attrs)
        last_beat_age = entry["last_beat_age"]
        if last_beat_age != nil
          beat_points << Snails::OTLP::Metrics.point(last_beat_age, time, attrs)
        end
        job = entry["job"]
        busy = job != nil
        busy_points << Snails::OTLP::Metrics.point(busy ? 1 : 0, time, attrs)
        if busy
          started_age = job["started_age"]
          if started_age != nil
            active_points << Snails::OTLP::Metrics.point(started_age, time, attrs)
          end
        end
      end
      entries = []
      entries << Snails::OTLP::Metrics.gauge_entry(
        "snails.job.loop.alive", "1", "1 while the loop is alive, 0 after it stopped.", alive_points
      )
      if !beat_points.empty?
        entries << Snails::OTLP::Metrics.gauge_entry(
          "snails.job.loop.last_beat.age", "s",
          "Seconds since the loop last completed a pass or finished a job.", beat_points
        )
      end
      entries << Snails::OTLP::Metrics.gauge_entry(
        "snails.job.loop.busy", "1", "1 while the loop is running a job, 0 otherwise.", busy_points
      )
      if !active_points.empty?
        entries << Snails::OTLP::Metrics.gauge_entry(
          "snails.job.loop.active_job.age", "s",
          "Seconds since the running job started; emitted only while the loop is busy.", active_points
        )
      end
      scope = {
        "scope" => { "name" => SCOPE_NAME, "version" => Snails.version },
        "metrics" => entries
      }
      Snails::OTLP::Metrics.body(Snails::OTLP::Resource.attributes, [ scope ])
    end
  end
end
