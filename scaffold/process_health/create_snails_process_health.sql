-- Process health persistence, sqlite variant.
-- snails_processes holds one row per started process token; its status and
-- heartbeat timestamps carry the process lifecycle and the loops column holds
-- the loop snapshot as JSON, replaced on every heartbeat.
--
-- `snails generate worker` stamps this file into db/migrate/ (with a UTC
-- timestamp version prefix) and regenerates db/schema.sql from the migration
-- files. Every statement is idempotent, so reapplying it over an existing
-- database is safe.
CREATE TABLE IF NOT EXISTS snails_processes (
  process_token TEXT PRIMARY KEY,
  role TEXT NOT NULL,
  pid INTEGER NOT NULL,
  hostname TEXT,
  status TEXT NOT NULL,
  started_at datetime NOT NULL,
  heartbeat_at datetime NOT NULL,
  stopped_at datetime,
  loops TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS index_snails_processes_on_status_and_heartbeat_at ON snails_processes (status, heartbeat_at);
CREATE INDEX IF NOT EXISTS index_snails_processes_on_status_and_stopped_at ON snails_processes (status, stopped_at);
