# Process-local health state for the job loops and the running job recorded by
# the common execution scope. The state lives in this process's memory; a
# heartbeat writer or HTTP surface reads it from another layer.
#
# @api internal
require "securerandom"

module ActiveJob
  module Health
    # loop roles the launcher registers
    KIND_SCHEDULER = "scheduler"
    KIND_WORKER = "worker"

    # loop and process states a snapshot or report carries
    STATE_IDLE = "idle"
    STATE_BUSY = "busy"
    STATE_STUCK = "stuck"
    STATE_STOPPED = "stopped"
    STATE_STALE = "stale"

    # lifecycle status stored on a persisted process row
    STATUS_RUNNING = "running"
    STATUS_STOPPING = "stopping"
    STATUS_STOPPED = "stopped"

    # seconds without a beat or running job before a live loop is stuck
    DEFAULT_STUCK_AFTER = 60.0

    # seconds between persisted heartbeats
    DEFAULT_HEARTBEAT_INTERVAL = 10.0

    # seconds without a heartbeat before a non-stopped process is stale
    DEFAULT_STALE_AFTER = 60.0

    # registered loop entries; tests clear the array between cases
    LOOPS = []
    LOCK = Mutex.new

    # the process identity starts empty and is minted once on first read
    TOKEN = [ "" ]
    TOKEN_LOCK = Mutex.new

    # the identity token minted for this process, stable for its lifetime.
    #
    # @api internal
    # @return [String] the process token
    def self.process_token
      token = TOKEN[0]
      if token != ""
        return token
      end
      TOKEN_LOCK.synchronize do
        if TOKEN[0] == ""
          TOKEN[0] = SecureRandom.hex(16)
        end
      end
      TOKEN[0]
    end

    # the process's monotonic clock in seconds — the time base for loop beats
    # and elapsed checks. Callers may pass another clock reading to keep
    # judgments deterministic in tests.
    #
    # @api internal
    # @return [Float] seconds on the monotonic clock
    def self.now
      Process.clock_gettime(Process::CLOCK_MONOTONIC)
    end

    # add a loop slot before its thread starts, so a snapshot taken right after
    # the launcher returns sees every loop. A duplicate slot is a caller error:
    # a restarted loop reuses its slot instead of registering another one.
    #
    # @api internal
    # @param kind [String] the loop kind — `scheduler` or `worker`
    # @param index [Integer] the zero-based loop index within the kind
    # @return [void]
    # @raise [ArgumentError] an unknown kind, a bad index, or a duplicate slot
    def self.register_loop(kind, index)
      validate_loop_key(kind, index)
      name = loop_name(kind, index)
      LOCK.synchronize do
        if find_loop(kind, index) != nil
          raise ArgumentError, "job health loop is already registered: " + name
        end
        LOOPS << {
          "name" => name, "kind" => kind, "index" => index,
          "alive" => false, "last_beat_at" => nil,
          "job" => nil, "restarts" => 0
        }
      end
    end

    # run a registered loop on the current thread, binding the thread's health
    # updates to that slot. The slot turns alive for the run and stopped when
    # the loop returns or raises. Running the same slot on two threads at once
    # is rejected before either starts.
    #
    # @api internal
    # @param kind [String] the loop kind — `scheduler` or `worker`
    # @param index [Integer] the zero-based loop index within the kind
    # @return [void]
    # @raise [ArgumentError] an unknown kind, a missing slot, or a running slot
    def self.run_loop(kind, index)
      validate_loop_key(kind, index)
      now = self.now
      entry = nil
      LOCK.synchronize do
        entry = find_loop(kind, index)
        if entry == nil
          raise ArgumentError, "job health loop is not registered: " + loop_name(kind, index)
        end
        if entry["alive"]
          raise ArgumentError, "job health loop is already running: " + entry["name"]
        end
        entry["alive"] = true
        entry["last_beat_at"] = now
        entry["job"] = nil
      end
      Thread.current[:snails_job_health_loop] = entry
      begin
        yield
      ensure
        Thread.current[:snails_job_health_loop] = nil
        LOCK.synchronize do
          entry["alive"] = false
          entry["job"] = nil
        end
      end
    end

    # record that the current loop completed a pass or finished a job. A call
    # from a thread outside a health loop is a no-op, so call-site execution
    # stays untracked.
    #
    # @api internal
    # @param now [Float | Integer] the current clock reading
    # @return [void]
    def self.beat(now = self.now)
      entry = Thread.current[:snails_job_health_loop]
      if entry == nil
        return
      end
      LOCK.synchronize do
        entry["last_beat_at"] = now
      end
    end

    # record the job the current loop is running. The start age in a snapshot
    # separates a legitimate long job from a loop that stopped making progress
    # outside any job.
    #
    # @api internal
    # @param name [String] the running job's class name
    # @param id [Integer, nil] the job id, when the adapter has one
    # @param now [Float | Integer] the current clock reading
    # @return [void]
    def self.begin_job(name, id, now = self.now)
      entry = Thread.current[:snails_job_health_loop]
      if entry == nil
        return
      end
      LOCK.synchronize do
        entry["last_beat_at"] = now
        entry["job"] = { "name" => name, "id" => id, "started_at" => now }
      end
    end

    # clear the current loop's running job and count the finish as a beat.
    #
    # @api internal
    # @param now [Float | Integer] the current clock reading
    # @return [void]
    def self.end_job(now = self.now)
      entry = Thread.current[:snails_job_health_loop]
      if entry == nil
        return
      end
      LOCK.synchronize do
        entry["job"] = nil
        entry["last_beat_at"] = now
      end
    end

    # copy the process token and every loop state at `now`. The result is a
    # detached copy: callers cannot mutate live state. A live loop with a
    # running job reports busy even when its last beat is older than
    # `stuck_after`; a live loop with no job and no beat within the threshold
    # reports stuck.
    #
    # @api internal
    # @param now [Float | Integer] the clock reading the elapsed ages are
    #   measured against
    # @param stuck_after [Float | Integer] positive seconds without a beat or
    #   running job before a live loop reports stuck
    # @return [Hash{String => Object}] the detached process health snapshot
    # @raise [ArgumentError] a non-numeric clock, or a non-positive threshold
    def self.snapshot(now = self.now, stuck_after = DEFAULT_STUCK_AFTER)
      if !now.is_a?(Numeric)
        raise ArgumentError, "job health snapshot now must be numeric seconds, got " + now.inspect
      end
      if !stuck_after.is_a?(Numeric) || stuck_after <= 0
        raise ArgumentError, "job health stuck_after must be positive seconds, got " + stuck_after.inspect
      end
      token = process_token
      loops = []
      LOCK.synchronize do
        LOOPS.each do |entry|
          loops << snapshot_loop(entry, now, stuck_after)
        end
      end
      { "process_token" => token, "loops" => loops }
    end

    # private on purpose: these serve the registry and snapshot contracts.
    def self.validate_loop_key(kind, index)
      if kind != KIND_SCHEDULER && kind != KIND_WORKER
        raise ArgumentError, "job health loop kind must be scheduler or worker, got " + kind.inspect
      end
      if !index.is_a?(Integer) || index < 0
        raise ArgumentError, "job health loop index must be a non-negative integer, got " + index.inspect
      end
    end

    def self.loop_name(kind, index)
      if kind == KIND_SCHEDULER && index == 0
        return KIND_SCHEDULER
      end
      kind + "_" + index.to_s
    end

    def self.find_loop(kind, index)
      i = 0
      while i < LOOPS.length
        entry = LOOPS[i]
        if entry["kind"] == kind && entry["index"] == index
          return entry
        end
        i = i + 1
      end
      nil
    end

    def self.snapshot_loop(entry, now, stuck_after)
      last_beat_at = entry["last_beat_at"]
      last_beat_age = nil
      if last_beat_at != nil
        last_beat_age = now - last_beat_at
      end
      alive = entry["alive"]
      job = entry["job"]
      job_view = nil
      if job != nil
        job_view = {
          "name" => job["name"],
          "id" => job["id"],
          "started_age" => now - job["started_at"]
        }
      end
      state = STATE_STOPPED
      if alive
        if job != nil
          state = STATE_BUSY
        elsif last_beat_age != nil && last_beat_age >= stuck_after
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

    private_class_method :validate_loop_key, :loop_name, :find_loop, :snapshot_loop

    # Advisory on this runtime: spinel accepts `private_constant` but does not
    # block an outside read. It marks these as core-internal, not app API.
    private_constant :LOCK, :TOKEN, :TOKEN_LOCK
  end
end
