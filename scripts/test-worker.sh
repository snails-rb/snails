#!/bin/bash
# Worker target contract: one app tree builds a server binary and a worker
# binary, the worker drains the DB-backed queue without listening, the
# server in producer-only mode serves /up without draining, and a stop
# signal ends the worker with exit 0.
#
# Usage: bash scripts/test-worker.sh
# Exit: 0=all cases pass, 1=failure.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLI="$ROOT/bin/snails"
WORK="$(mktemp -d)"
APP="$WORK/worker-smoke"
PORT=3100

pids=()
cleanup() {
  local pid
  for pid in ${pids[@]+"${pids[@]}"}; do
    kill "$pid" >/dev/null 2>&1 || true
  done
  if [[ ${KEEP_WORK:-} == 1 ]]; then
    echo "KEPT=$WORK"
  else
    rm -rf "$WORK"
  fi
}
trap cleanup EXIT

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

wait_status() { # wait_status <id> <want> — poll the queue row up to ~15s.
  local id="$1" want="$2" status="" tries=0
  while ((tries < 30)); do
    status="$(sqlite3 "$APP/storage/development.sqlite3" "select status from snails_queue_jobs where id=$id;" 2>/dev/null || true)"
    [[ $status == "$want" ]] && break
    sleep 0.5
    tries=$((tries + 1))
  done
  printf '%s' "$status"
}

command -v sqlite3 >/dev/null || { echo "FAIL: sqlite3 CLI not found" >&2; exit 1; }

SNAILS_DIR="$ROOT" "$CLI" new "$APP" >"$WORK/new.log" 2>&1 || { cat "$WORK/new.log" >&2; exit 1; }
"$CLI" generate worker "$APP" >"$WORK/generate-worker.log" 2>&1 || { cat "$WORK/generate-worker.log" >&2; exit 1; }
if grep -q "healthcheck: disable: true" "$WORK/generate-worker.log"; then
  chk "worker generator prints the healthcheck disable step" "printed" "printed"
else
  chk "worker generator prints the healthcheck disable step" "missing" "printed"
fi
if grep -q 'CREATE TABLE.*snails_processes' "$APP/db/schema.sql" 2>/dev/null; then
  chk "worker generator stamps the process health table" "present" "present"
else
  chk "worker generator stamps the process health table" "missing" "present"
fi
"$CLI" generate job_queue "$APP" >"$WORK/generate-job-queue.log" 2>&1 || { cat "$WORK/generate-job-queue.log" >&2; exit 1; }
"$CLI" verify-scaffold "$APP" >"$WORK/verify.log" 2>&1; code=$?
chk "verify-scaffold accepts the worker target" "$code" "0"

mkdir -p "$APP/app/jobs" "$APP/tmp"
cp "$ROOT/scripts/fixtures/worker_probe_job.rb" "$APP/app/jobs/worker_probe_job.rb"
cp "$ROOT/scripts/fixtures/worker_fatal_job.rb" "$APP/app/jobs/worker_fatal_job.rb"
sed -i 's/ActiveJob\.queue_adapter = ActiveJob::ProcessQueue/ActiveJob.queue_adapter = ActiveJob::DatabaseQueue/' "$APP/config/environment.rb"
sed -i '/ActiveJob.queue_adapter = ActiveJob::DatabaseQueue/a ActiveJob.recurring(Snails::Queue::PruneJob, 5)' "$APP/config/environment.rb"
grep -q 'ActiveJob::DatabaseQueue' "$APP/config/environment.rb" || { echo "FAIL: test could not select the DB queue adapter" >&2; exit 1; }
"$CLI" gen-require-all "$APP" >/dev/null 2>&1 || { echo "FAIL: gen-require-all" >&2; exit 1; }
"$CLI" migrate apply --app "$APP" >"$WORK/migrate.log" 2>&1 || { cat "$WORK/migrate.log" >&2; exit 1; }

(cd "$APP" && SNAILS_DIR="$ROOT" ./bin/build-binary) >"$WORK/build.log" 2>&1; code=$?
chk "build-binary exits 0 with a worker target" "$code" "0"
chk "server binary was built" "$([[ -x $APP/build/worker-smoke ]] && echo yes || echo no)" "yes"
chk "worker binary was built" "$([[ -x $APP/build/worker-smoke-worker ]] && echo yes || echo no)" "yes"

# The worker profile carries no serving entry: the server entry and the
# dispatch pipeline stay out of its require graph. The route table itself
# loads (identity lookups such as `Snails::Main.routes_for` run in job code),
# but nothing in the worker graph dispatches a request.
if grep -Eq 'require_relative "\.\./(snails/main/server|snails/main/dispatch|snails)"' "$APP/snails-core/boot/worker.rb"; then
  chk "worker profile excludes the serving entry" "included" "excluded"
else
  chk "worker profile excludes the serving entry" "excluded" "excluded"
fi

sqlite3 "$APP/storage/development.sqlite3" \
  "insert into snails_queue_jobs (name,payload,status,scheduled_at,attempts,created_at,updated_at) values ('WorkerProbeJob','\"first\"','pending',datetime('now'),0,datetime('now'),datetime('now'));"

# --- worker process: drains, does not listen, stops on TERM with exit 0.
# `exec` keeps $! on the binary itself: a plain subshell would take the TERM
# and orphan the still-running worker.
(cd "$APP" && exec ./build/bin/worker-smoke-worker >"$WORK/worker.log" 2>&1) &
worker_pid=$!
pids+=("$worker_pid")
status="$(wait_status 1 succeeded)"
chk "worker drained the queued job" "$status" "succeeded"
chk "job body ran in the worker" "$(cat "$APP/tmp/worker-probe.txt" 2>/dev/null || echo missing)" "ran:first:routes=1"
if (echo > "/dev/tcp/127.0.0.1/$PORT") 2>/dev/null; then
  chk "worker does not listen" "listening" "closed"
else
  chk "worker does not listen" "closed" "closed"
fi
kill -TERM "$worker_pid"
wait "$worker_pid"; code=$?
chk "worker exits 0 on TERM" "$code" "0"

# --- a loop that stops on a fatal failure ends the worker process non-zero:
# the container restart policy is the supervisor.
sqlite3 "$APP/storage/development.sqlite3" \
  "insert into snails_queue_jobs (name,payload,status,scheduled_at,attempts,created_at,updated_at) values ('WorkerFatalJob','null','pending',datetime('now'),0,datetime('now'),datetime('now'));"
(cd "$APP" && timeout 15 ./build/bin/worker-smoke-worker) >"$WORK/worker-fatal.log" 2>&1; code=$?
chk "worker exits non-zero when a loop stops" "$code" "1"

# --- server entry validation: a bad WORKER_CONCURRENCY fails before the
# server binds a port or writes its startup record.
(cd "$APP" && WORKER_CONCURRENCY=abc timeout 10 ./build/bin/worker-smoke) >"$WORK/server-bad-env.log" 2>&1; code=$?
chk "server binary rejects a bad WORKER_CONCURRENCY" "$([[ $code -ne 0 ]] && echo rejected || echo accepted)" "rejected"
if grep -Eq 'process\.started|started on port' "$WORK/server-bad-env.log"; then
  chk "server fails before process.started" "logged" "silent"
else
  chk "server fails before process.started" "silent" "silent"
fi

# --- worker binary refuses producer-only mode instead of idling.
(cd "$APP" && WORKER_CONCURRENCY=0 timeout 10 ./build/bin/worker-smoke-worker) >"$WORK/worker-zero.log" 2>&1; code=$?
chk "worker binary rejects WORKER_CONCURRENCY=0" "$([[ $code -ne 0 ]] && echo rejected || echo accepted)" "rejected"
if grep -q "worker process requires WORKER_CONCURRENCY" "$WORK/worker-zero.log"; then
  chk "worker rejection names the setting" "named" "named"
else
  chk "worker rejection names the setting" "missing" "named"
fi

# --- server in producer-only mode: serves, enqueues, never drains.
probe_id="$(sqlite3 "$APP/storage/development.sqlite3" \
  "insert into snails_queue_jobs (name,payload,status,scheduled_at,attempts,created_at,updated_at) values ('WorkerProbeJob','\"second\"','pending',datetime('now'),0,datetime('now'),datetime('now')); select last_insert_rowid();")"
(cd "$APP" && exec env WORKER_CONCURRENCY=0 PORT=$PORT ./build/bin/worker-smoke >"$WORK/server.log" 2>&1) &
server_pid=$!
pids+=("$server_pid")
up=""
for _ in 1 2 3 4 5 6 7 8 9 10; do
  up="$(curl -fsS -m 2 "http://127.0.0.1:$PORT/up" 2>/dev/null || true)"
  [[ $up == *'"status":"ok"'* ]] && break
  sleep 1
done
chk "producer server answers /up" "$([[ $up == *'"status":"ok"'* ]] && echo yes || echo no)" "yes"
sleep 2
status="$(sqlite3 "$APP/storage/development.sqlite3" "select status from snails_queue_jobs where id=$probe_id;")"
chk "producer server did not drain the job" "$status" "pending"
kill -TERM "$server_pid"
wait "$server_pid"; code=$?
chk "producer server exits 0 on TERM" "$code" "0"

# --- bin/dev: with a worker target it runs the pair itself — producer
# server beside the worker — so a recurring occurrence enqueued by the
# server's scheduler is drained by the worker child. --skip-build serves
# the binaries build-binary just made; the recurring line above is already
# compiled in.
prune_done="$(sqlite3 "$APP/storage/development.sqlite3" "select count(*) from snails_queue_jobs where name='Snails::Queue::PruneJob' and status='succeeded';")"
(cd "$APP" && timeout --preserve-status -s TERM 30 env PORT=$PORT SNAILS_DIR="$ROOT" ./bin/dev --skip-build >"$WORK/dev.log" 2>&1); code=$?
chk "bin/dev stops both processes on TERM" "$code" "0"
if grep -q "worker worker-smoke-worker alongside" "$WORK/dev.log"; then
  chk "bin/dev announces the worker alongside" "announced" "announced"
else
  chk "bin/dev announces the worker alongside" "missing" "announced"
fi
prune_after="$(sqlite3 "$APP/storage/development.sqlite3" "select count(*) from snails_queue_jobs where name='Snails::Queue::PruneJob' and status='succeeded';")"
chk "bin/dev worker drained the recurring job" "$([[ $prune_after -gt $prune_done ]] && echo yes || echo no)" "yes"

integrity="$(sqlite3 "$APP/storage/development.sqlite3" "PRAGMA integrity_check;")"
chk "sqlite database passes integrity_check after the worker pair" "$integrity" "ok"

echo "$pass passed, $fail failed"
if ((fail > 0)); then
  echo "--- worker log ---" >&2; cat "$WORK/worker.log" >&2 2>/dev/null || true
  echo "--- worker fatal log ---" >&2; cat "$WORK/worker-fatal.log" >&2 2>/dev/null || true
  echo "--- server log ---" >&2; cat "$WORK/server.log" >&2 2>/dev/null || true
  echo "--- server bad-env log ---" >&2; cat "$WORK/server-bad-env.log" >&2 2>/dev/null || true
  echo "--- dev log ---" >&2; cat "$WORK/dev.log" >&2 2>/dev/null || true
  exit 1
fi
exit 0
