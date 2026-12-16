#!/bin/bash
# Shared-runtime vendor: copy the snails core into an app tree's snails-core/.
#
# The boot entry (snails-core/boot.rb) and the all profile
# (snails-core/boot/all.rb) ship inside snails-core/; the app owns
# config/boot.rb, the one-line profile selection the entry requires. An app
# tree must not carry a top-level boot.rb. A tree that still has one is
# refused before anything is written — its entry must move to the core boot
# first.
#
# Progress is printed on stderr; a plain run writes no stdout report (the
# CLI's `synced` line is the result). --verbose adds internal paths and
# absolute app paths; the default progress stays app-relative.
#
# Usage: cli/sync-runtime.sh <app_root> [--verbose]
#   <app_root>    the app tree that owns snails-core/ (e.g. src,
#                 apps/demo). <app_root>/snails-core is replaced
#                 wholesale (existing files are deleted).
set -euo pipefail

ENGINE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SNAILS_ROOT="$(cd "$ENGINE_DIR/.." && pwd)"
# shellcheck source=vendor-dir.sh
source "$ENGINE_DIR/vendor-dir.sh"
# shellcheck source=boot-profile.sh
source "$ENGINE_DIR/boot-profile.sh"
# shellcheck source=targets.sh
source "$ENGINE_DIR/targets.sh"
CORE="$SNAILS_ROOT/runtime"

APP_ROOT=""
verbose=0
while (($#)); do
  case "$1" in
    --verbose) verbose=1; shift ;;
    -*) echo "usage: snails sync <app_root> [--verbose]" >&2; exit 1 ;;
    *) APP_ROOT="$1"; shift ;;
  esac
done

[[ -n $APP_ROOT ]] || { echo "usage: snails sync <app_root> [--verbose]" >&2; exit 1; }
[[ -d $APP_ROOT ]] || { echo "[snails] no such app root: $APP_ROOT — pass the app root (the directory with pins.toml)" >&2; exit 2; }
if [[ -f $APP_ROOT/config/db.rb ]]; then
  echo "[snails] config/db.rb is retired — rename it to config/database.rb and update its require; sync stopped" >&2
  exit 2
fi
[[ -d $CORE ]] || { echo "[snails] the installed CLI is missing its runtime core — reinstall or upgrade snails" >&2; exit 1; }

# Progress lines name app-relative paths by default; absolute paths and the
# vendor directory name are internal, so only --verbose prints them.
created_from_scaffold() { # <path>
  local path="$1" rel="${1#"$APP_ROOT"/}"
  [[ -d $path ]] && rel+="/"
  if ((verbose)); then
    echo "[snails] created $path from the scaffold" >&2
  else
    echo "[snails] created $rel from the scaffold" >&2
  fi
}

# The app-level boot.rb is retired: the entry is <vendored core>/boot.rb and
# the selected profile lives in the app-owned config/boot.rb, which the copy
# below carries. Refuse before writing, so an existing app is not left
# half-migrated (main.rb would still require a file that no longer exists).
if [[ -f "$APP_ROOT/boot.rb" ]]; then
  echo "[snails] boot.rb is retired — replace main.rb with the current scaffold entry (a fresh 'snails new' app shows it), delete boot.rb, then rerun sync" >&2
  exit 1
fi

DST="$APP_ROOT/$SNAILS_VENDOR_DIR"

# Stamp the framework version metadata into the vendored copy. A
# distribution artifact already carries the published values; a checkout
# sync passes the resolved revision through SNAILS_VERSION/SNAILS_REV, so
# the binary reports the revision it was built from. An old core without
# the file predates the feature and is left untouched.
stamp_version() {
  local file="$DST/snails/version.rb" version="${SNAILS_VERSION:-}" rev="${SNAILS_REV:-}"
  if [[ ! -f $file ]]; then
    if ((verbose)); then
      echo "[snails] core has no $SNAILS_VENDOR_DIR/snails/version.rb — version metadata skipped" >&2
    fi
    return 0
  fi
  [[ -n $version && -n $rev ]] || return 0
  awk -v version="$version" -v rev="$rev" '
    /^[[:space:]]*VERSION = / { print "  VERSION = \"" version "\""; next }
    /^[[:space:]]*REV = /     { print "  REV = \"" rev "\""; next }
    { print }
  ' "$file" > "$file.stamp"
  mv "$file.stamp" "$file"
  if ! grep -Fqx "  VERSION = \"$version\"" "$file" ||
     ! grep -Fqx "  REV = \"$rev\"" "$file"; then
    echo "[snails] could not write version metadata to $file — the vendored core has an unexpected layout; reinstall or upgrade the CLI, then rerun sync" >&2
    exit 1
  fi
}

# Replacing the core wholesale is correct for a real change, but a no-op
# sync should not rewrite the whole tree or print copy progress. Compare
# first: the version metadata is stamped separately, so a stamp-only
# difference is not a core change.
core_changed=0
core_files=0
stamp_needed=0
if [[ ! -d $DST ]]; then
  core_changed=1
else
  core_diff="$(diff -rq "$CORE" "$DST" 2>/dev/null || true)"
  if [[ -n $core_diff && -n "$(printf '%s\n' "$core_diff" | grep -v '/snails/version.rb')" ]]; then
    core_changed=1
  fi
fi
if [[ -n ${SNAILS_VERSION:-} && -n ${SNAILS_REV:-} && -f $DST/snails/version.rb ]]; then
  if ! grep -Fqx "  VERSION = \"$SNAILS_VERSION\"" "$DST/snails/version.rb" ||
     ! grep -Fqx "  REV = \"$SNAILS_REV\"" "$DST/snails/version.rb"; then
    stamp_needed=1
  fi
fi
if ((core_changed)); then
  rm -rf "$DST"
  cp -R "$CORE" "$DST"
  stamp_version
  core_files="$(find "$DST" -type f | wc -l)"
  if ((verbose)); then
    echo "[snails] core -> $DST ($core_files files)" >&2
  else
    echo "[snails] core synced ($core_files files)" >&2
  fi
elif ((stamp_needed)); then
  stamp_version
fi

# DB adapter: the app owns the choice in config/database.rb (the core boot
# chain requires `config/database`), so the vendored core carries both
# backends with no such file and stays byte-identical across adapters.

# App tree: config/application.rb, config/environment.rb, and the
# config/database.rb configuration (all required by the core boot chain)
# are core defaults, so missing files are created from the scaffold seed
# (created once; contents are app-owned afterwards, and sync never
# rewrites them). This seeding fills gaps in an existing tree — a pin
# bump whose new boot chain requires a file the tree predates, or a
# deleted file. `snails new` stamps its own complete copy of a fresh
# tree before it calls sync, so a fresh run's guards all hit and sync
# only vendors and verifies. The gen/* files are not seeded here: new
# stamps them on a fresh tree and the generators create or refresh them
# at the build gate, so a missing gen file is left for verify to name
# and the gate to repair. Then verify the scaffold contract
# (canonical byte match + GET /up + single definition — compare only, exit 1
# on violation).
# Runtime-only staging trees (no config/ and no app/, e.g. --check) have
# no app contract and are skipped.
if [[ -d $APP_ROOT/config || -d $APP_ROOT/app ]]; then
  boot_profile_name="$(boot_profile_for "$APP_ROOT" 2>/dev/null || true)"

  # The app load list — seeded once like config/application.rb. It requires
  # the generated gen/*.rb lists, and the boot chain requires this file only.
  # A oneshot tree that lost this file gets the lite list its profile
  # loads, not the all-groups list.
  dst="$APP_ROOT/config/codegen.rb"
  if [[ ! -f $dst ]]; then
    mkdir -p "$APP_ROOT/config"
    if [[ $boot_profile_name == oneshot ]]; then
      cp "$SNAILS_ROOT/scaffold/oneshot/config/codegen.rb" "$dst"
    else
      cp "$SNAILS_ROOT/scaffold/seed/config/codegen.rb" "$dst"
    fi
    created_from_scaffold "$dst"
  fi

  # The app config reopen the core boot chain requires — seeded once
  # like gen/*: the values stay app-owned (core-default placeholders).
  dst="$APP_ROOT/config/application.rb"
  if [[ ! -f $dst ]]; then
    mkdir -p "$APP_ROOT/config"
    cp "$SNAILS_ROOT/scaffold/seed/config/application.rb" "$dst"
    created_from_scaffold "$dst"
  fi

  # The app-owned boot profile the vendored boot entry requires — seeded
  # once. The seed selects `all`; a oneshot app edits this file (or
  # `snails new --oneshot` stamps it), not a sync rewrite.
  dst="$APP_ROOT/config/boot.rb"
  if [[ ! -f $dst ]]; then
    mkdir -p "$APP_ROOT/config"
    cp "$SNAILS_ROOT/scaffold/seed/config/boot.rb" "$dst"
    created_from_scaffold "$dst"
  fi

  # The app environment the boot chain's last require names — seeded once
  # from the project template the same way (the boot-settings block is the
  # core default; the file is app-owned afterwards).
  dst="$APP_ROOT/config/environment.rb"
  if [[ ! -f $dst ]]; then
    mkdir -p "$APP_ROOT/config"
    cp "$SNAILS_ROOT/scaffold/new/config/environment.rb" "$dst"
    created_from_scaffold "$dst"
  fi

  # The database configuration the core boot chain requires: seeded once
  # from the scaffold/new template as sqlite. The app owns the file after
  # that; `snails new --database=postgresql` stamps pg directly, and a
  # missing file on an existing app is a partial tree that starts on sqlite.
  # The oneshot profile has no database, so it never seeds the file.
  is_oneshot_profile=0
  if [[ "$(boot_profile_for "$APP_ROOT" 2>/dev/null || true)" == oneshot ]]; then
    is_oneshot_profile=1
  fi
  dst="$APP_ROOT/config/database.rb"
  if [[ ! -f $dst && $is_oneshot_profile == 0 ]]; then
    backend="sqlite"
    mkdir -p "$APP_ROOT/config"
    content="$(<"$SNAILS_ROOT/scaffold/new/config/database.rb")"
    printf '%s\n' "${content//__DB_BACKEND__/$backend}" > "$dst"
    echo "[snails] config/database.rb seeded: require_relative \"../$SNAILS_VENDOR_DIR/database/$backend\" — app-owned; edit it to switch adapters" >&2
  fi

  # The worker entry — seeded once when a worker bin stub already exists
  # (the stub declares the target; the canonical entry it requires is a
  # core default). Without a stub there is no worker target to complete,
  # and sync never creates one.
  dst="$APP_ROOT/main_worker.rb"
  if [[ ! -f $dst ]]; then
    for candidate in "$APP_ROOT"/bin/*.rb; do
      if is_worker_target "$candidate"; then
        cp "$SNAILS_ROOT/scaffold/main_worker.rb" "$dst"
        created_from_scaffold "$dst"
        break
      fi
    done
  fi

  # Test target (the test program that shares the core boot chain) — a core
  # default, created once from the scaffold when missing. Contents are
  # app-owned afterwards (sync never rewrites the directory). Gives every
  # app a runnable /up smoke; the app grows its own cases under test/.
  #
  # The runners are NOT seeded: they are CLI engines in the core engine
  # tree (`snails harness test|dev`), and the generated bin/test and bin/dev
  # wrappers hand off there. A copy in the app tree would drift from the
  # engine, so this directory seeds the test helper, env, and case skeleton
  # only.
  if [[ -e "$APP_ROOT/harness" ]]; then
    echo "[snails] harness/ is retired — move the cases to test/ and the support to test/support/; sync stopped" >&2
    exit 1
  fi
  if [[ ! -d "$APP_ROOT/test" ]]; then
    cp -R "$SNAILS_ROOT/scaffold/test" "$APP_ROOT/test"
    created_from_scaffold "$APP_ROOT/test"
  else
    # A migrated app already has test/, so the directory seed does not run.
    # Seed the support files the contract requires, create-once; an existing
    # helper or env stays app-owned.
    mkdir -p "$APP_ROOT/test/support"
    for rel in test/support/test_helper.rb test/support/test.env; do
      if [[ ! -f "$APP_ROOT/$rel" ]]; then
        cp "$SNAILS_ROOT/scaffold/$rel" "$APP_ROOT/$rel"
        created_from_scaffold "$APP_ROOT/$rel"
      fi
    done
  fi
  # The contract check's success line is its own result (verify-scaffold is
  # also a standalone command). Inside a sync it is one step, and the CLI's
  # result line reports the run; failures still abort through stderr.
  bash "$ENGINE_DIR/verify-scaffold.sh" "$APP_ROOT" >/dev/null
else
  if ((verbose)); then
    echo "[snails] scaffold contract skipped (no app files): $APP_ROOT" >&2
  else
    echo "[snails] scaffold contract skipped (no app files)" >&2
  fi
fi

if ((core_changed)); then
  if ((verbose)); then
    echo "[snails] done: $core_files files in $DST" >&2
  else
    echo "[snails] done: $core_files files" >&2
  fi
fi
