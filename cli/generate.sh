#!/bin/bash
# `snails generate <generator> [<app_root>]` — write a feature's files into
# an app tree. The generator names the feature, and the written files belong
# to the app tree.
#
# Two generators ship today:
#
#   worker — the out-of-process job runner target. Writes the worker entry
#           (bin/<app>-worker.rb from scaffold/worker_bin.rb, with the app
#           name substituted) and the canonical main_worker.rb, and stamps
#           the process health table migration
#           (db/migrate/<UTC version>_create_snails_process_health[.pg].sql)
#           when it is not present. Then prints the wiring that stays
#           app-owned: the Dockerfile copy line, the compose service, and the
#           server's producer-only setting. The entry files belong to the app
#           tree once written; verify-scaffold holds main_worker.rb
#           byte-for-byte against scaffold/.
#
#   job_queue — the database-backed job queue. Writes the migration file
#           (db/migrate/<UTC version>_create_snails_queue[.pg].sql) and
#           regenerates the schema dump (db/schema.sql) with `migrate dump`
#           — one writer, so the generated migration and the committed
#           schema dump agree by construction (pg needs PG_URL: dump
#           replays the migrations into a throwaway database on its server). Then
#           prints the config/environment.rb lines to add (the queue
#           adapter selection, plus the retention registration commented
#           out — retention is opt-in). The DDL template lives in
#           scaffold/queue/ — the same file the core harness contract
#           cases read, so an app receives exactly the file under test.

# The schema dump and the migration are written together (a schema dump is
# provisioning, a migration is history). The run is idempotent either way: an
# existing migration stops it, and queue tables already in the schema dump
# mean the app owns its own history.
#
# Usage:
#   bash cli/generate.sh job_queue|worker [<app_root>]
#   <app_root> omitted resolves through cli/app-root.sh (nearest
#   database configuration at or above $PWD; outside the app, pass it).
#
# Exit: 0 = written · 0 = already present · 2 = usage error (unknown
# generator or flag, unresolvable app root, missing or ambiguous database
# configuration)
set -euo pipefail

# App-root resolution and adapter detection are shared engines: one rule
# for every surface.
GEN_SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=app-root.sh
source "$GEN_SCRIPTS/app-root.sh"
# shellcheck source=database-adapter.sh
source "$GEN_SCRIPTS/database-adapter.sh"
# shellcheck source=boot-profile.sh
source "$GEN_SCRIPTS/boot-profile.sh"
# shellcheck source=pins.sh
source "$GEN_SCRIPTS/pins.sh"

QUEUE_TEMPLATE_SQLITE="create_snails_queue.sql"
QUEUE_TEMPLATE_PG="create_snails_queue.pg.sql"
PROCESS_HEALTH_TEMPLATE_SQLITE="create_snails_process_health.sql"
PROCESS_HEALTH_TEMPLATE_PG="create_snails_process_health.pg.sql"

die() {
  local code="$1"
  shift
  echo "[snails] $*" >&2
  exit "$code"
}

generator="${1:-}"
case "$generator" in
  "")  die 2 "usage: snails generate <generator> [<app_root>] — generators: job_queue, worker" ;;
  job_queue|worker) shift ;;
  *)   die 2 "unknown generator: $generator — generators: job_queue, worker" ;;
esac

app_root="${1:-}"
if (($# > 1)); then
  die 2 "usage: snails generate $generator [<app_root>]"
fi
if [[ -z $app_root ]]; then
  app_root="$(resolve_app_root '[snails]' '<app_root>')" || exit 2
else
  # An explicit argument may be the repository root of a src/ layout; when
  # the argument is omitted, resolve_app_root applies the same rule.
  app_root="$(app_root_for "$app_root")"
fi
[[ -d $app_root ]] || die 2 "no such app root: $app_root — pass the app root (the directory with pins.toml)"

next_migration_version() {
  local version
  version="$(date -u +%Y%m%d%H%M%S)"
  while compgen -G "$app_root/db/migrate/${version}_*.sql" >/dev/null; do
    version="$((10#$version + 1))"
  done
  printf '%s' "$version"
}

stamp_process_health_migration() {
  local adapter template migration_name existing_migration version migration_rel repair_arg migrate_command candidate
  adapter="$(database_adapter_for "$app_root")" || return 2
  template="$GEN_SCRIPTS/../scaffold/process_health/$PROCESS_HEALTH_TEMPLATE_SQLITE"
  migration_name="$PROCESS_HEALTH_TEMPLATE_SQLITE"
  if [[ $adapter == pg ]]; then
    template="$GEN_SCRIPTS/../scaffold/process_health/$PROCESS_HEALTH_TEMPLATE_PG"
    migration_name="$PROCESS_HEALTH_TEMPLATE_PG"
  fi
  [[ -f $template ]] || die 1 "the installed CLI is missing its process health migration template (scaffold/process_health/$migration_name) — reinstall or upgrade snails"
  existing_migration=""
  for candidate in "$app_root"/db/migrate/*_create_snails_process_health*.sql; do
    [[ -f $candidate ]] || continue
    existing_migration="$candidate"
    break
  done
  if [[ -n $existing_migration ]]; then
    echo "[snails] process_health migration already present: ${existing_migration#"$app_root"/} — nothing to do"
    return 0
  fi
  if [[ -f $app_root/db/schema.sql ]] && grep -q 'CREATE TABLE.*snails_processes' "$app_root/db/schema.sql"; then
    echo "[snails] process health table already exists in db/schema.sql — no files written"
    return 0
  fi
  if [[ $adapter == pg && -z ${PG_URL:-} ]]; then
    die 2 "no pg target: set PG_URL — generate rebuilds the schema dump by replaying the migrations"
  fi
  version="$(next_migration_version)"
  mkdir -p "$app_root/db/migrate"
  migration_rel="db/migrate/${version}_${migration_name}"
  cp "$template" "$app_root/$migration_rel"
  bash "$GEN_SCRIPTS/migrate.sh" dump --app "$app_root"
  echo "[snails] process_health added: ${migration_rel} + db/schema.sql"
  repair_arg="$(app_root_argument "$app_root")"
  migrate_command="snails migrate apply"
  [[ -n $repair_arg ]] && migrate_command+=" --app $(shell_quote "$repair_arg")"
  echo "then apply the migration: $migrate_command"
  return 0
}

if [[ $generator == worker ]]; then
  boot_profile="$(boot_profile_for "$app_root" 2>/dev/null || true)"
  if [[ $boot_profile == oneshot ]]; then
    die 2 "the oneshot profile has no database or job queue — a worker target needs a server app"
  fi
  if [[ $boot_profile == worker ]]; then
    die 2 "this app already boots as a worker (config/boot.rb selects the worker profile) — no second target to add"
  fi
  pins_file="$(pins_discover "$app_root")"
  [[ -n $pins_file ]] || die 2 "no pins file at or above $app_root — add pins.toml (snails new stamps one)"
  app_name="$(pins_get "$pins_file" APP_NAME '[snails]')" || exit 1
  [[ -n $app_name ]] || die 1 "pins.toml is missing APP_NAME — the worker target is named from it"

  main_worker_template="$GEN_SCRIPTS/../scaffold/main_worker.rb"
  worker_bin_template="$GEN_SCRIPTS/../scaffold/worker_bin.rb"
  [[ -f $main_worker_template && -f $worker_bin_template ]] || die 1 "the installed CLI is missing its worker entry templates (scaffold/main_worker.rb, scaffold/worker_bin.rb) — reinstall or upgrade snails"

  main_worker_rel="main_worker.rb"
  worker_bin_rel="bin/${app_name}-worker.rb"
  app_name_sed="${app_name//&/\\&}"
  app_name_sed="${app_name_sed//\//\\/}"
  expected_bin="$(sed "s/__APP_NAME__/${app_name_sed}/g" "$worker_bin_template")"

  # Drift is a hard stop, never an overwrite: both files are canonical once
  # stamped, and verify-scaffold holds them to the same bytes.
  if [[ -f $app_root/$main_worker_rel ]] && ! cmp -s "$main_worker_template" "$app_root/$main_worker_rel"; then
    die 1 "$main_worker_rel differs from the scaffold entry — restore it from scaffold/main_worker.rb (worker overrides belong in config/environment.rb as Snails::Main::Worker)"
  fi
  if [[ -f $app_root/$worker_bin_rel ]] && [[ "$(cat "$app_root/$worker_bin_rel")" != "$expected_bin" ]]; then
    die 1 "$worker_bin_rel differs from the scaffold stub — restore it (run: snails generate worker on a tree without the file)"
  fi

  worker_files_existed=0
  if [[ -f $app_root/$worker_bin_rel && -f $app_root/$main_worker_rel ]]; then
    worker_files_existed=1
  fi

  if (( worker_files_existed == 0 )); then
    mkdir -p "$app_root/bin"
    if [[ ! -f $app_root/$main_worker_rel ]]; then
      cp "$main_worker_template" "$app_root/$main_worker_rel"
    fi
    if [[ ! -f $app_root/$worker_bin_rel ]]; then
      printf '%s\n' "$expected_bin" > "$app_root/$worker_bin_rel"
    fi
    echo "[snails] worker target added: $worker_bin_rel + $main_worker_rel"
    echo "next steps — put the worker binary in the image if it is not there yet (Dockerfile, after the server binary copy):"
    echo "  COPY --from=app-build \"/app/build/bin/${app_name}-worker\" /usr/local/bin/app-worker"
    echo "then add a worker service to compose: command /usr/local/bin/app-worker, no ports,"
    echo "  and disable the image's /up healthcheck on it with healthcheck: disable: true"
    echo "the server service runs producer-only: WORKER_CONCURRENCY=0 (needs a serializing queue adapter in config/environment.rb)"
  fi
  stamp_process_health_migration
  if (( worker_files_existed == 1 )); then
    echo "[snails] worker target already present: $worker_bin_rel + $main_worker_rel"
  fi
  exit 0
fi

adapter="$(database_adapter_for "$app_root")" || exit 2

template="$GEN_SCRIPTS/../scaffold/queue/$QUEUE_TEMPLATE_SQLITE"
migration_name="$QUEUE_TEMPLATE_SQLITE"
if [[ $adapter == pg ]]; then
  template="$GEN_SCRIPTS/../scaffold/queue/$QUEUE_TEMPLATE_PG"
  migration_name="$QUEUE_TEMPLATE_PG"
fi
[[ -f $template ]] || die 1 "the installed CLI is missing its queue migration template (scaffold/queue/$migration_name) — reinstall or upgrade snails"

# An already-generated migration ends the run; the app owns whatever
# history follows from it.
existing_migration=""
for candidate in "$app_root"/db/migrate/*_create_snails_queue*.sql; do
  [[ -f $candidate ]] || continue
  existing_migration="$candidate"
  break
done
if [[ -n $existing_migration ]]; then
  echo "[snails] job_queue migration already present: ${existing_migration#"$app_root"/} — nothing to do"
  exit 0
fi

# Queue tables in the schema dump mean the app already has the queue
# (through its own migration history or a hand-written schema). Writing a
# second history for them would misrepresent who created what.
if [[ -f $app_root/db/schema.sql ]] && grep -q 'CREATE TABLE.*snails_queue_jobs' "$app_root/db/schema.sql"; then
  echo "[snails] job_queue tables already exist in db/schema.sql — no files written"
  exit 0
fi

version="$(next_migration_version)"
mkdir -p "$app_root/db/migrate"
migration_rel="db/migrate/${version}_${migration_name}"
cp "$template" "$app_root/$migration_rel"

# One writer for both adapters: dump replays the migration files —
# sqlite into a temp file, pg into a throwaway database via PG_URL.
if [[ $adapter == pg && -z ${PG_URL:-} ]]; then
  die 2 "no pg target: set PG_URL — generate rebuilds the schema dump by replaying the migrations"
fi
bash "$GEN_SCRIPTS/migrate.sh" dump --app "$app_root"

echo "[snails] job_queue added: ${migration_rel} + db/schema.sql"
echo "next steps — in config/environment.rb:"
echo "  ActiveJob.queue_adapter = ActiveJob::DatabaseQueue"
echo "  # retention is off by default; finished rows accumulate until you enable it:"
echo "  # ActiveJob.recurring(Snails::Queue::PruneJob, 86400)"
repair_arg="$(app_root_argument "$app_root")"
migrate_command="snails migrate apply"
[[ -n $repair_arg ]] && migrate_command+=" --app $(shell_quote "$repair_arg")"
echo "then apply the migration: $migrate_command"
