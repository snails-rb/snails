#!/bin/bash
# Regression test for `snails generate process_health` (cli/generate.sh) —
# the stamp path for the process health registry tables.
#
# Cases: the sqlite run writes the migration (UTC version prefix) and
# regenerates the schema dump through `migrate dump` (one writer), the output
# names both writes and the apply step, a rerun is a one-line no-op, tables
# already in the schema dump write nothing, the pg app gets the `.pg` variant
# and the same dump/verify flow on a reachable server (dump replays into a
# throwaway database via PG_URL), and `migrate verify` proves the generated
# history reproduces the generated schema dump on both adapters. Skipped
# entirely when no postgres is reachable (not counted).
#
# Usage: bash scripts/test-generate-process-health.sh
# Exit: 0=all cases pass, 1=failure.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLI="$ROOT/bin/snails"
TEMPLATE="$ROOT/scaffold/process_health/create_snails_process_health.sql"
TEMPLATE_PG="$ROOT/scaffold/process_health/create_snails_process_health.pg.sql"
# shellcheck source=pg-scratch.sh
source "$ROOT/scripts/pg-scratch.sh"

WORK="$(mktemp -d)"
if [[ ${KEEP_WORK:-} == 1 ]]; then
  trap 'echo "KEPT=$WORK"' EXIT
else
  trap 'rm -rf "$WORK"' EXIT
fi

pass=0
fail=0
chk() { # chk <name> <got> <want>
  if [[ $2 == "$3" ]]; then
    pass=$((pass + 1))
    echo "ok: $1"
  else
    fail=$((fail + 1))
    echo "FAIL: $1 (got '$2', want '$3')"
  fi
}
chk_has() { # chk_has <name> <haystack> <needle>
  if [[ $2 == *"$3"* ]]; then
    pass=$((pass + 1))
    echo "ok: $1"
  else
    fail=$((fail + 1))
    echo "FAIL: $1 (missing '$3' in: $2)"
  fi
}

# --- sqlite app fixture: just the database configuration the adapter
# detection reads (the generator writes the rest itself).
APP="$WORK/app"
mkdir -p "$APP/config"
printf 'APP_NAME="genph-fixture"\n' > "$APP/pins.toml"
printf 'require_relative "../snails-core/database/sqlite"\n' > "$APP/config/database.rb"

out="$("$CLI" generate process_health "$APP" 2>&1)"; code=$?
chk "sqlite run exits 0" "$code" "0"
chk_has "result names both writes" "$out" "process_health added: db/migrate/"
chk_has "result names the schema dump" "$out" "+ db/schema.sql"
chk_has "result names the apply step" "$out" "snails migrate apply --app"

migration="$(printf '%s\n' "$APP"/db/migrate/*_create_snails_process_health.sql)"
chk "one migration was written" "$(printf '%s\n' "$APP"/db/migrate/*_create_snails_process_health.sql | grep -c .)" "1"
chk "migration has a UTC timestamp version" "$(basename "$migration" | grep -c '^[0-9]\{14\}_create_snails_process_health\.sql$')" "1"
chk "migration bytes are the shipped template" "$(cmp -s "$migration" "$TEMPLATE" && echo same || echo differ)" "same"
chk "schema dump carries the process tables" "$(grep -c 'CREATE TABLE.*snails_processes\|CREATE TABLE.*snails_process_loops' "$APP/db/schema.sql")" "2"
chk "schema dump carries the process columns" "$(grep -c '^  stopped_at \|^  job_started_at ' "$APP/db/schema.sql")" "2"

out="$(cd "$WORK" && "$CLI" migrate verify --app "$APP" 2>&1)"; code=$?
chk "migrate verify agrees with the schema dump" "$code" "0"
chk_has "verify reports the agreement" "$out" "schema dump matches the migration files"

# --- rerun: one line, no second history.
before="$(ls "$APP/db/migrate" | wc -l | tr -d ' ')"
out="$("$CLI" generate process_health "$APP" 2>&1)"; code=$?
chk "rerun exits 0" "$code" "0"
chk_has "rerun reports the existing migration" "$out" "process_health migration already present"
chk "rerun writes no second migration" "$(ls "$APP/db/migrate" | wc -l | tr -d ' ')" "$before"

# --- tables already in the schema dump: the app owns its history.
SCHEMA_ONLY="$WORK/schema-only"
mkdir -p "$SCHEMA_ONLY/config" "$SCHEMA_ONLY/db"
printf 'require_relative "../snails-core/database/sqlite"\n' > "$SCHEMA_ONLY/config/database.rb"
cat "$TEMPLATE" > "$SCHEMA_ONLY/db/schema.sql"
out="$("$CLI" generate process_health "$SCHEMA_ONLY" 2>&1)"; code=$?
chk "existing schema dump exits 0" "$code" "0"
chk_has "existing schema dump is a one-line result" "$out" "process health tables already exist in db/schema.sql — no files written"
chk "existing schema dump writes no migration" "$(ls "$SCHEMA_ONLY/db/migrate" 2>/dev/null | wc -l | tr -d ' ')" "0"

# --- help lists the generator and its command help exits 0.
out="$("$CLI" generate 2>&1)"; code=$?
chk "generate lists process_health" "$code" "0"
chk_has "the generator list names process_health" "$out" "process_health"
out="$("$CLI" help generate process_health 2>&1)"; code=$?
chk "generate process_health help exits 0" "$code" "0"
chk_has "the command help has the usage line" "$out" "Usage: snails generate process_health"

# --- pg app: the adapter's own DDL variant — and generate needs a
# reachable server: dump replays the migrations into a throwaway database
# on it (PG_URL), then renders the schema dump with pg_dump.
if pg_scratch_available; then
  if ! pg_scratch_create "snails_generate_process_health_test"; then
    echo "[test-generate-process-health] could not create scratch database $PG_DB" >&2
    exit 1
  fi
  trap 'pg_scratch_drop' EXIT
  export PG_URL="$PG_TARGET"

  PGAPP="$WORK/pgapp"
  mkdir -p "$PGAPP/config"
  printf 'APP_NAME="genph-pg-fixture"\n' > "$PGAPP/pins.toml"
  printf 'require_relative "../snails-core/database/postgresql"\n' > "$PGAPP/config/database.rb"
  out="$("$CLI" generate process_health "$PGAPP" 2>&1)"; code=$?
  chk "pg run exits 0" "$code" "0"
  pg_migration="$(printf '%s\n' "$PGAPP"/db/migrate/*_create_snails_process_health.pg.sql)"
  chk "pg migration has the .pg adapter suffix" "$(printf '%s\n' "$PGAPP"/db/migrate/*_create_snails_process_health.pg.sql | grep -c .)" "1"
  chk "pg migration bytes are the shipped template" "$(cmp -s "$pg_migration" "$TEMPLATE_PG" && echo same || echo differ)" "same"
  chk "pg schema dump carries no sqlite DDL" "$(grep -c 'AUTOINCREMENT' "$PGAPP/db/schema.sql")" "0"
  chk "pg schema dump carries the process tables" "$(grep -c 'CREATE TABLE.*snails_processes\|CREATE TABLE.*snails_process_loops' "$PGAPP/db/schema.sql")" "2"
  out="$("$CLI" migrate verify --app "$PGAPP" 2>&1)"; code=$?
  chk "pg migrate verify agrees with the schema dump" "$code" "0"
  chk_has "pg verify reports the agreement" "$out" "schema dump matches"
  psql "$PG_URL" -q -v ON_ERROR_STOP=1 -f "$pg_migration" >/dev/null 2>&1; code=$?
  chk "pg template applies cleanly" "$code" "0"
  chk "pg process table exists" "$(psql "$PG_URL" -tAc "SELECT count(*) FROM information_schema.tables WHERE table_name='snails_processes';")" "1"
  chk "pg loop table exists" "$(psql "$PG_URL" -tAc "SELECT count(*) FROM information_schema.tables WHERE table_name='snails_process_loops';")" "1"
  chk "pg job_id column is bigint" "$(psql "$PG_URL" -tAc "SELECT count(*) FROM information_schema.columns WHERE table_name='snails_process_loops' AND column_name='job_id' AND data_type='bigint';")" "1"
else
  echo "skip: no postgres reachable at $PG_ADMIN (pg cases not counted)"
fi

echo "$pass passed, $fail failed"
if ((fail > 0)); then exit 1; fi
exit 0
