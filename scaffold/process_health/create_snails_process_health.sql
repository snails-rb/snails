-- Process health persistence, sqlite variant.
-- snails_processes holds one row per started process token; its status and
-- heartbeat timestamps carry the process lifecycle. snails_process_loops
-- holds the per-loop snapshot for that process, replaced on every heartbeat.
--
-- `snails generate process_health` stamps this file into db/migrate/ (with a
-- UTC timestamp version prefix) and regenerates db/schema.sql from the
-- migration files. Every statement is idempotent, so reapplying it over an
-- existing database is safe.
CREATE TABLE IF NOT EXISTS snails_processes (
  process_token TEXT PRIMARY KEY,
  role TEXT NOT NULL,
  pid INTEGER NOT NULL,
  hostname TEXT,
  status TEXT NOT NULL,
  started_at datetime NOT NULL,
  heartbeat_at datetime NOT NULL,
  stopped_at datetime
);
CREATE INDEX IF NOT EXISTS index_snails_processes_on_status_and_heartbeat_at ON snails_processes (status, heartbeat_at);
CREATE INDEX IF NOT EXISTS index_snails_processes_on_status_and_stopped_at ON snails_processes (status, stopped_at);

CREATE TABLE IF NOT EXISTS snails_process_loops (
  process_token TEXT NOT NULL,
  name TEXT NOT NULL,
  kind TEXT NOT NULL,
  loop_index INTEGER NOT NULL,
  alive INTEGER NOT NULL,
  last_beat_at datetime,
  job_name TEXT,
  job_id INTEGER,
  job_started_at datetime,
  restarts INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (process_token, name)
);
CREATE INDEX IF NOT EXISTS index_snails_process_loops_on_process_token_and_kind ON snails_process_loops (process_token, kind, loop_index);
