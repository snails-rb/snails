require_relative "test_helper"
require_relative "harness_runner"
require_relative "test_database"

# Snails::ProcessHealth (core) — the process registry, heartbeat recorder,
# clock-injected report, and retention job. The setup rebuilds both process
# health tables from the shipped DDL template each case; rows are inserted
# directly where a case tests the reader judgment, and through the recorder
# where a case tests the write path.
class ProcessHealthTest < TestBase
  def setup
    TestDatabase.configure!("snails_process_health")
    TestDatabase.load_process_health_schema!
    ActiveJob::Health::LOOPS.clear
    Snails::ProcessHealth::Recorder::ROLE[0] = nil
    Snails::ProcessHealth::Recorder::HOSTNAME[0] = nil
    Snails::ProcessHealth::Recorder::STATUS[0] = Snails::ProcessHealth::STATUS_RUNNING
    Snails::ProcessHealth::Recorder::THREAD[0] = nil
    Snails::ProcessHealth::Recorder::STOP_REQUESTED[0] = false
  end

  def scalar(sql, values = nil)
    row = Sqlx::Base.row_by_sql(sql, values)
    return nil if row.nil?

    row[row.keys[0]]
  end

  def table_columns(table)
    if TestDatabase.pg?
      Sqlx::Base.rows_by_sql("SELECT column_name AS name FROM information_schema.columns " +
                             "WHERE table_schema = current_schema() AND table_name = ?" +
                             " ORDER BY ordinal_position", [ table ]).map { |row| row["name"] }
    else
      Sqlx::Base.rows_by_sql("PRAGMA table_info(" + table + ")").map { |row| row["name"] }
    end
  end

  def index_names(table)
    if TestDatabase.pg?
      Sqlx::Base.rows_by_sql("SELECT indexname AS name FROM pg_indexes " +
                             "WHERE schemaname = current_schema() AND tablename = ?", [ table ]).map { |row| row["name"] }
    else
      Sqlx::Base.rows_by_sql("SELECT name FROM sqlite_master WHERE type = 'index' AND tbl_name = ?",
                             [ table ]).map { |row| row["name"] }
    end
  end

  def insert_process(token, status, heartbeat_at, started_at = nil, stopped_at = nil, role = "worker", pid = 100)
    start = started_at.nil? ? heartbeat_at : started_at
    Sqlx::Base.write(
      "INSERT INTO snails_processes (process_token, role, pid, hostname, status, started_at, heartbeat_at, stopped_at)" +
      " VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
      [ token, role, pid, "node-a", status, start, heartbeat_at, stopped_at ]
    )
  end

  def insert_loop(token, name, kind, loop_index, alive, last_beat_at, job_name = nil, job_id = nil, job_started_at = nil, restarts = 0)
    Sqlx::Base.write(
      "INSERT INTO snails_process_loops (process_token, name, kind, loop_index, alive, last_beat_at, job_name, job_id, job_started_at, restarts)" +
      " VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)",
      [ token, name, kind, loop_index, alive ? 1 : 0, last_beat_at, job_name, job_id, job_started_at, restarts ]
    )
  end

  def find_process(token)
    rows = Snails::ProcessHealth::ProcessRecord.find_by_sql(
      "SELECT " + Snails::ProcessHealth::ProcessRecord.projection + " FROM " + Snails::ProcessHealth::ProcessRecord.table_name +
      " WHERE process_token = ?", [ token ]
    )
    rows[0]
  end

  def find_entry(report, token)
    found = nil
    report.each do |entry|
      if entry["process_token"] == token
        found = entry
      end
    end
    found
  end

  # The shipped DDL templates and the model declarations describe the same
  # columns, time/boolean columns are declared, and the retention indexes ship.
  def test_the_templates_and_models_declare_the_same_columns
    assert_equal Snails::ProcessHealth::ProcessRecord.only_columns.map { |c| c.to_s }.sort, table_columns("snails_processes").sort
    assert_equal Snails::ProcessHealth::LoopRecord.only_columns.map { |c| c.to_s }.sort, table_columns("snails_process_loops").sort
    declared = Snails::ProcessHealth::LoopRecord.only_columns.map { |c| c.to_s }
    Snails::ProcessHealth::LoopRecord.datetime_columns.each do |name|
      assert_equal true, declared.include?(name)
    end
    Snails::ProcessHealth::LoopRecord.boolean_columns.each do |name|
      assert_equal true, declared.include?(name)
    end
    assert_equal true, index_names("snails_processes").include?("index_snails_processes_on_status_and_heartbeat_at")
    assert_equal true, index_names("snails_processes").include?("index_snails_processes_on_status_and_stopped_at")
  end

  # Registration writes the process row and its live loop snapshot under the
  # in-memory process token, and the stored row builds through the model.
  def test_register_writes_the_process_row_and_its_loop_snapshot
    ActiveJob::Health.register_loop(ActiveJob::Health::KIND_WORKER, 0)
    now = Time.utc(2026, 12, 1, 0, 0, 0)
    ActiveJob::Health.run_loop(ActiveJob::Health::KIND_WORKER, 0) do
      Snails::ProcessHealth::Recorder.register(role: "worker", hostname: "node-a", now: now)
    end
    token = ActiveJob::Health.process_token
    process = find_process(token)
    assert_equal token, process.process_token
    assert_equal "worker", process.role
    assert_equal Process.pid, process.pid
    assert_equal "node-a", process.hostname
    assert_equal "running", process.status
    assert_equal now.to_i, process.started_at.to_i
    assert_equal now.to_i, process.heartbeat_at.to_i
    assert_equal nil, process.stopped_at
    loop_row = Snails::ProcessHealth::LoopRecord.find_by_sql(
      "SELECT " + Snails::ProcessHealth::LoopRecord.projection + " FROM " + Snails::ProcessHealth::LoopRecord.table_name
    )[0]
    assert_equal token, loop_row.process_token
    assert_equal "worker_0", loop_row.name
    assert_equal "worker", loop_row.kind
    assert_equal 0, loop_row.loop_index
    assert_equal true, loop_row.alive
    assert_equal nil, loop_row.job_name
    assert_equal 0, loop_row.restarts
  end

  # The heartbeat advances the timestamp; stopping keeps heartbeating under
  # the stopping status; stop writes the stopped row with stopped_at and
  # refuses later heartbeats.
  def test_heartbeat_stopping_and_stop_lifecycle
    t1 = Time.utc(2026, 12, 1, 0, 0, 0)
    t2 = Time.utc(2026, 12, 1, 0, 0, 10)
    t3 = Time.utc(2026, 12, 1, 0, 0, 20)
    t4 = Time.utc(2026, 12, 1, 0, 0, 30)
    Snails::ProcessHealth::Recorder.register(role: "worker", now: t1)
    token = ActiveJob::Health.process_token
    Snails::ProcessHealth::Recorder.heartbeat(t2)
    process = find_process(token)
    assert_equal "running", process.status
    assert_equal t2.to_i, process.heartbeat_at.to_i
    assert_equal t1.to_i, process.started_at.to_i
    Snails::ProcessHealth::Recorder.mark_stopping(t3)
    process = find_process(token)
    assert_equal "stopping", process.status
    assert_equal nil, process.stopped_at
    assert_equal t3.to_i, process.heartbeat_at.to_i
    Snails::ProcessHealth::Recorder.stop(t4)
    process = find_process(token)
    assert_equal "stopped", process.status
    assert_equal t4.to_i, process.stopped_at.to_i
    assert_equal t4.to_i, process.heartbeat_at.to_i
    refused = false
    begin
      Snails::ProcessHealth::Recorder.heartbeat(t4)
    rescue ArgumentError
      refused = true
    end
    assert_equal true, refused
  end

  # A second registration, a bad role/hostname/time, and heartbeat before
  # registration fail at the entry instead of writing a partial row.
  def test_recorder_validation_failures
    bad = 0
    begin
      Snails::ProcessHealth::Recorder.register(role: "", now: Time.utc(2026, 12, 1))
    rescue ArgumentError
      bad += 1
    end
    begin
      Snails::ProcessHealth::Recorder.register(role: "worker", hostname: "", now: Time.utc(2026, 12, 1))
    rescue ArgumentError
      bad += 1
    end
    begin
      Snails::ProcessHealth::Recorder.heartbeat(Time.utc(2026, 12, 1))
    rescue ArgumentError
      bad += 1
    end
    Snails::ProcessHealth::Recorder.register(role: "worker", now: Time.utc(2026, 12, 1))
    begin
      Snails::ProcessHealth::Recorder.register(role: "worker", now: Time.utc(2026, 12, 1))
    rescue ArgumentError
      bad += 1
    end
    assert_equal 4, bad
  end

  # Missing process health tables fail registration with a message naming the
  # generator and the migrate step, and leave the recorder unregistered.
  def test_register_without_tables_fails_with_the_apply_guide
    TestDatabase.drop_tables!("snails_process_loops", "snails_processes")
    message = ""
    raised = false
    begin
      Snails::ProcessHealth::Recorder.register(role: "worker", now: Time.utc(2026, 12, 1))
    rescue RuntimeError => failure
      raised = true
      message = failure.message
    end
    assert_equal true, raised
    assert_equal true, message.include?("snails generate process_health")
    assert_equal true, message.include?("snails migrate apply")
    assert_equal nil, Snails::ProcessHealth::Recorder::ROLE[0]
  end

  # The report judges each process against the injected clock: a stopped row
  # is stopped, an old heartbeat is stale, a fresh loop with a running job is
  # busy even past the threshold, a fresh loop without a job or beat is stuck,
  # and fresh idle loops leave the process idle.
  def test_report_classifies_processes_and_loops_at_the_injected_clock
    now = Time.utc(2026, 12, 1, 12, 0, 0)
    insert_process("tok-idle", "running", now - 5, now - 100)
    insert_loop("tok-idle", "worker_0", "worker", 0, true, now - 5)
    insert_process("tok-busy", "running", now - 5, now - 100)
    insert_loop("tok-busy", "worker_0", "worker", 0, true, now - 600, "LongJob", 7, now - 600)
    insert_process("tok-stuck", "running", now - 5, now - 100)
    insert_loop("tok-stuck", "worker_0", "worker", 0, true, now - 600)
    insert_process("tok-stale", "running", now - 120, now - 200)
    insert_loop("tok-stale", "worker_0", "worker", 0, true, now - 120)
    insert_process("tok-stopped", "stopped", now - 30, now - 200, now - 30)
    insert_loop("tok-stopped", "worker_0", "worker", 0, false, now - 30)
    insert_process("tok-stopping", "stopping", now - 2, now - 100)
    insert_loop("tok-stopping", "worker_0", "worker", 0, true, now - 2)

    report = Snails::ProcessHealth.report(now, stale_after: 60, loop_stuck_after: 60)
    assert_equal 6, report.length

    idle = find_entry(report, "tok-idle")
    assert_equal "idle", idle["state"]
    assert_equal "running", idle["status"]
    assert_equal "idle", idle["loops"][0]["state"]
    assert_equal nil, idle["loops"][0]["job"]

    busy = find_entry(report, "tok-busy")
    assert_equal "busy", busy["state"]
    assert_equal "busy", busy["loops"][0]["state"]
    assert_equal "LongJob", busy["loops"][0]["job"]["name"]
    assert_equal 7, busy["loops"][0]["job"]["id"]
    assert_equal true, busy["loops"][0]["job"]["started_age"] > 500

    stuck = find_entry(report, "tok-stuck")
    assert_equal "stuck", stuck["state"]
    assert_equal "stuck", stuck["loops"][0]["state"]
    assert_equal nil, stuck["loops"][0]["job"]

    stale = find_entry(report, "tok-stale")
    assert_equal "stale", stale["state"]

    stopped = find_entry(report, "tok-stopped")
    assert_equal "stopped", stopped["state"]
    assert_equal "stopped", stopped["loops"][0]["state"]
    assert_equal false, stopped["loops"][0]["alive"]

    stopping = find_entry(report, "tok-stopping")
    assert_equal "stopping", stopping["status"]
    assert_equal "idle", stopping["state"]

    bad = 0
    begin
      Snails::ProcessHealth.report(now, stale_after: 0)
    rescue ArgumentError
      bad += 1
    end
    begin
      Snails::ProcessHealth.report(now, loop_stuck_after: 0)
    rescue ArgumentError
      bad += 1
    end
    assert_equal 2, bad
  end

  # Prune deletes stopped rows past `stopped_at` and stale rows past
  # `heartbeat_at`, and removes their loop rows with them; recent rows stay.
  def test_prune_removes_old_processes_and_their_loops
    now = Time.now.utc
    old = 8.days.ago(now)
    insert_process("tok-old-stopped", "stopped", old, old - 10, old)
    insert_loop("tok-old-stopped", "worker_0", "worker", 0, false, old)
    insert_process("tok-old-stale", "running", old, old - 10)
    insert_loop("tok-old-stale", "worker_0", "worker", 0, true, old)
    insert_process("tok-recent-stopped", "stopped", now - 10, now - 100, now - 10)
    insert_loop("tok-recent-stopped", "worker_0", "worker", 0, false, now - 10)
    insert_process("tok-recent-running", "running", now - 5, now - 100)
    insert_loop("tok-recent-running", "worker_0", "worker", 0, true, now - 5)

    Snails::ProcessHealth::PruneJob.perform(nil)
    assert_equal 2, scalar("SELECT COUNT(*) FROM snails_processes")
    assert_equal 2, scalar("SELECT COUNT(*) FROM snails_process_loops")
    assert_equal 0, scalar("SELECT COUNT(*) FROM snails_processes WHERE process_token = 'tok-old-stale'")
  end

  # One prune call deletes at most the batch limit; the job repeats until a
  # short batch leaves no old row behind.
  def test_prune_respects_the_batch_limit_and_the_job_repeats
    now = Time.now.utc
    old = 8.days.ago(now)
    insert_process("tok-a", "stopped", old, old, old)
    insert_loop("tok-a", "worker_0", "worker", 0, false, old)
    insert_process("tok-b", "stopped", old, old, old)
    insert_loop("tok-b", "worker_0", "worker", 0, false, old)

    deleted = Snails::ProcessHealth::ProcessRecord.prune_before!(now, limit: 1)
    assert_equal 1, deleted
    assert_equal 1, scalar("SELECT COUNT(*) FROM snails_processes")
    assert_equal 1, scalar("SELECT COUNT(*) FROM snails_process_loops")
    Snails::ProcessHealth::PruneJob.perform(nil)
    assert_equal 0, scalar("SELECT COUNT(*) FROM snails_processes")
    assert_equal 0, scalar("SELECT COUNT(*) FROM snails_process_loops")
  end

  # The background recorder writes an initial row, advances its heartbeat on
  # the interval, and stop joins the thread and writes the stopped row.
  def test_started_recorder_heartbeats_and_stops
    interval = 0.05
    Snails::ProcessHealth::Recorder.start(role: "worker", hostname: "node-a", interval: interval)
    token = ActiveJob::Health.process_token
    initial = Sqlx::Database.with_connection { find_process(token).heartbeat_at }
    changed = false
    attempts = 0
    while attempts < 200
      current = Sqlx::Database.with_connection { find_process(token).heartbeat_at }
      if current.to_f > initial.to_f
        changed = true
        break
      end
      sleep(0.01)
      attempts = attempts + 1
    end
    assert_equal true, changed
    Snails::ProcessHealth::Recorder.stop(Time.utc(2026, 12, 1, 12, 0, 0))
    process = Sqlx::Database.with_connection { find_process(token) }
    assert_equal "stopped", process.status
    assert_equal nil, Snails::ProcessHealth::Recorder::THREAD[0]
  end
end

FixtureRunner.run(ProcessHealthTest, [
  "test_the_templates_and_models_declare_the_same_columns",
  "test_register_writes_the_process_row_and_its_loop_snapshot",
  "test_heartbeat_stopping_and_stop_lifecycle",
  "test_recorder_validation_failures",
  "test_register_without_tables_fails_with_the_apply_guide",
  "test_report_classifies_processes_and_loops_at_the_injected_clock",
  "test_prune_removes_old_processes_and_their_loops",
  "test_prune_respects_the_batch_limit_and_the_job_repeats",
  "test_started_recorder_heartbeats_and_stops"
])
