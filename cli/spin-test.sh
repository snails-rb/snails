#!/bin/bash
# Test bundle runner — compile the test target and run each case file in
# its own process, diffing stdout against that file's `.expected` snapshot.
#
# spinel has no per-file incremental build: `spin test` recompiles the
# whole app graph for every test file. This bundles every
# test/**/*_test.rb into one entry point, compiles it once, and
# dispatches by ENV index — the per-file snapshot contract and process
# isolation stay intact.
#
# With --shards=N the cases are split across N bundles, each with its own
# entry, compiled in parallel. Analysis is single-threaded inside one
# compile, so parallel shards are the only way a multi-core host shortens
# the wall time; the app graph is analyzed once per shard. Each bundle keeps
# its own mtime cache, so a test-only edit invalidates only the shard that
# carries it. `--server-entry` stays one bundle (the server and every test
# share a binary).
#
# The bundle is a verification target, not a release artifact: it compiles
# with spinel's unit cache (`--incremental`) so a test-only edit reuses the
# cached objects of the unchanged app graph. The frontend still runs in full;
# this trims the C compile, not the analysis. Production binaries stay
# release builds. A sharded compile divides the host's C-compile jobs across
# the concurrent shards instead of letting each one claim every core.
#
# With --server-entry the same binary also carries the app server: the entry
# starts it when SNAILS_TEST_SERVER=1, so the gate boots one compiled graph
# instead of building a separate server and test binary. The test helper is
# required unconditionally before that branch; requiring it inside the branch
# loses top-level constants such as SessionHelper under spinel AOT.
#
# The gate lives in each case file (`Snails::Harness.file_selected?`). For a
# single file, `cd <spin_root> && spin test test/<file>` works — the test
# target has no manifest of its own, so it builds from the spin root and
# shares the app's spin.toml.
#
# The gate engine (`snails harness test`) invokes this from the core
# engine tree — the app tree carries no copy of it.
#
# usage: bash cli/spin-test.sh <app_root> [--no-cache] [--server-entry]
#        [--build-only] [--shards=N] [<case file>...]
#   <app_root>     the spin root; test cases live under <app_root>/test
#   --no-cache     compile even when the bundle is newer than every source
#   --server-entry include the app server in the bundle (SNAILS_TEST_SERVER=1
#                  starts it); requires exactly one bin/*.rb target
#   --shards=N     split the cases across N bundles compiled in parallel
#                  (default 1; not with --server-entry)
#   --build-only   compile (or reuse) the bundles, print their paths, and exit
#   <case file>    run only these case files; a path under the test dir
#                  or the spin root (no globbing, no basename matching —
#                  an unknown name fails). Omitted = the whole suite.
set -euo pipefail

die() {
  printf '[snails] %s\n' "$1" >&2
  exit 1
}

# Lexical absolute-path resolution — like `File.expand_path`, with explicit
# `~` handling: `.`/`..` and duplicate slashes are removed, nothing has to
# exist, and symlinks are left alone.
normalize_path() {
  local path="$1" part result=""
  local -a parts
  # shellcheck disable=SC2088
  case $path in
    "~") path="$HOME" ;;
    "~/"*) path="$HOME/${path#\~/}" ;;
  esac
  if [[ $path != /* ]]; then
    path="$PWD/$path"
  fi
  local IFS=/
  set -f
  # shellcheck disable=SC2206
  parts=($path)
  set +f
  for part in "${parts[@]}"; do
    case $part in
      '' | .) ;;
      ..)
        [[ -z $result ]] || result="${result%/*}"
        ;;
      *) result="$result/$part" ;;
    esac
  done
  printf '%s\n' "${result:-/}"
}

# Sharded compiles divide the host's C-compile jobs across the concurrent
# shards; this is the only reason the runner needs the core count. `nproc`
# is Linux, `hw.ncpu` is macOS, and one is the safe answer elsewhere.
cpu_count() {
  if command -v nproc >/dev/null 2>&1; then
    nproc
  elif command -v sysctl >/dev/null 2>&1; then
    sysctl -n hw.ncpu 2>/dev/null || printf '1\n'
  else
    printf '1\n'
  fi
}

usage="usage: bash cli/spin-test.sh <app_root> [--no-cache] [--shards=N] [<case file>...]"
(( $# > 0 )) || die "$usage"
[[ -n $1 ]] || die "$usage"
APP_ROOT="$(normalize_path "$1")"
shift
SPIN_ROOT="${SPIN_ROOT:-}"
if [[ -n $SPIN_ROOT ]]; then
  SPIN_ROOT="$(normalize_path "$SPIN_ROOT")"
else
  SPIN_ROOT="$APP_ROOT"
fi
# The app-tree core dir is owned by cli/vendor-dir.sh; the CLI exports it.
# The literal fallback keeps a direct invocation of this runner working.
VENDOR_DIR="${SNAILS_VENDOR_DIR:-snails-core}"
TEST_ROOT="$APP_ROOT/test"
BUILD_DIR="$TEST_ROOT/build"
BUILD_TEST="$BUILD_DIR/test"
ENTRY="$BUILD_DIR/spin_test_bundle.rb"
BUNDLE="$BUILD_TEST/spin_test_bundle"
SPINEL="${SPINEL:-spinel}"
RUNNER="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"

[[ -d $SPIN_ROOT ]] || die "spin root not found: $SPIN_ROOT"
[[ -d $TEST_ROOT ]] || die "test dir not found: $TEST_ROOT"

# The snails CLI is located without hardcoding a local path: the CLI that set
# SNAILS_CLI (the one invoking the test engine) is authoritative;
# otherwise SNAILS_DIR (the checkout), otherwise `snails` on PATH. Both core
# assembly and the require-all generator are CLI engines.
snails_cli() {
  if [[ -n ${SNAILS_CLI:-} ]]; then
    printf '%s\n' "$SNAILS_CLI"
  elif [[ -n ${SNAILS_DIR:-} ]]; then
    printf '%s\n' "$SNAILS_DIR/bin/snails"
  else
    command -v snails 2>/dev/null || true
  fi
}
CLI="$(snails_cli)"
[[ -n $CLI && -x $CLI ]] || die "snails CLI not found; set SNAILS_DIR to the snails checkout (or put snails on PATH)"

# The vendored core is not committed, so assemble it from the pinned core
# when it is missing. The gate runner or a prior build may have done it
# already.
if [[ ! -d $SPIN_ROOT/$VENDOR_DIR ]]; then
  "$CLI" sync "$SPIN_ROOT" >&2 || die "core assembly failed"
fi

# require-all files (gen/*): spinel is AOT, so a folder-wide require
# cannot be expressed without codegen. The generator is a core engine
# (`bin/snails gen-require-all`) — the app tree carries no copy of it; the
# content-gated write keeps the source mtimes used below stable. Its own
# report goes to stderr: stdout is the runner's result (and, with
# --build-only, the bundle path).
"$CLI" gen-require-all "$SPIN_ROOT" >&2 || die "require-all generation failed (update the CLI if it predates bin/snails gen-require-all)"

# Case files: Ruby's Dir.glob(`**/*_test.rb`) semantics — hidden entries
# are skipped, and the list is byte-sorted (the same contract as the
# previous runner, so selection and the entry order do not drift).
tests=()
if [[ -d $TEST_ROOT ]]; then
  while IFS= read -r path; do
    tests+=("$path")
  done < <(find "$TEST_ROOT" -mindepth 1 \
    \( -name '.*' -prune \) -o \
    \( -type f -name '*_test.rb' -print \) | LC_ALL=C sort)
fi
(( ${#tests[@]} > 0 )) || die "no test files: $TEST_ROOT/**/*_test.rb"

# Resolve one case-file selector against the compiled set. A selector is a
# path: absolute, or relative to the test dir or the spin root. There is
# no globbing and no basename matching (two directories can contain files
# with the same basename), so an unknown name stops the run and lists what
# exists; a typo can never quietly run more than the caller asked for.
resolve_case_file() {
  local name="$1" candidate test_path
  local -a candidates=()
  # shellcheck disable=SC2088
  case $name in
    "~") name="$HOME" ;;
    "~/"*) name="$HOME/${name#\~/}" ;;
  esac
  if [[ $name == /* ]]; then
    candidates+=("$(normalize_path "$name")")
  else
    candidates+=("$(normalize_path "$TEST_ROOT/$name")")
    candidates+=("$(normalize_path "$SPIN_ROOT/$name")")
  fi
  for candidate in "${candidates[@]}"; do
    for test_path in "${tests[@]}"; do
      if [[ $test_path == "$candidate" ]]; then
        printf '%s\n' "$candidate"
        return 0
      fi
    done
  done
  printf '[snails] no such case file: %s\n' "$name" >&2
  printf '[snails] case files (a path under the test dir or the spin root):\n' >&2
  for test_path in "${tests[@]}"; do
    printf '[snails]   %s\n' "${test_path#"$TEST_ROOT"/}" >&2
  done
  return 1
}

# Case-file selection: positional args name the files to run (see
# `resolve_case_file`). Nothing is selected = the whole suite; the entries
# below still carry every file, so a selection changes only which processes
# run — the compiled bundles and their mtime caches stay valid.
NO_CACHE=0
SERVER_ENTRY=0
BUILD_ONLY=0
SHARDS=1
selectors=()
for arg in "$@"; do
  case $arg in
    --no-cache) NO_CACHE=1 ;;
    --server-entry) SERVER_ENTRY=1 ;;
    --build-only) BUILD_ONLY=1 ;;
    --shards=*) SHARDS="${arg#--shards=}" ;;
    --) ;;
    *) selectors+=("$arg") ;;
  esac
done
case $SHARDS in
  '' | *[!0-9]*) die "--shards needs a positive integer (got: $SHARDS)" ;;
esac
if (( SHARDS < 1 )); then
  die "--shards needs a positive integer (got: $SHARDS)"
fi

# The server entry is the single bin/*.rb target `spin build` would compile.
# The generated entry lives under <app_root>/test/build, so the target is
# reachable as ../../bin/<name>.rb only while the spin root is the app root.
if (( SERVER_ENTRY )); then
  [[ $SPIN_ROOT == "$APP_ROOT" ]] || die "--server-entry requires the spin root to be the app root (spin root $SPIN_ROOT, app root $APP_ROOT)"
  if (( SHARDS > 1 )); then
    die "--server-entry compiles one verification binary; drop --shards (got: $SHARDS)"
  fi
  shopt -s nullglob
  server_bins=("$SPIN_ROOT"/bin/*.rb)
  shopt -u nullglob
  (( ${#server_bins[@]} == 1 )) || die "expected exactly one bin/*.rb target for the server entry: ${server_bins[*]:-none}"
  SERVER_TARGET="$(basename "${server_bins[0]}" .rb)"
fi

wanted=()
for name in ${selectors[@]+"${selectors[@]}"}; do
  resolved="$(resolve_case_file "$name")" || exit 1
  wanted+=("$resolved")
done
selected=()
if (( ${#wanted[@]} == 0 )); then
  selected=("${!tests[@]}")
else
  for i in "${!tests[@]}"; do
    for name in "${wanted[@]}"; do
      if [[ ${tests[$i]} == "$name" ]]; then
        selected+=("$i")
        break
      fi
    done
  done
fi

# 1. Shard assignment. Cases are split by source size, largest first, each
#    reaching the least-loaded shard — analysis cost tracks source size
#    closely enough that a byte balance beats round-robin. One shard keeps
#    the unsuffixed entry and bundle paths, so an app that never passes
#    --shards sees the same cache files as before.
if (( SHARDS > ${#tests[@]} )); then
  SHARDS=${#tests[@]}
fi
entries=()
bundles=()
if (( SHARDS > 1 )); then
  for ((s = 0; s < SHARDS; s++)); do
    entries[s]="$BUILD_DIR/spin_test_bundle.$((s + 1)).rb"
    bundles[s]="$BUILD_TEST/spin_test_bundle.$((s + 1))"
  done
else
  entries=("$ENTRY")
  bundles=("$BUNDLE")
fi
size_of=()
for i in "${!tests[@]}"; do
  size_of[i]="$(wc -c < "${tests[$i]}" | tr -d ' ')"
done
order=()
while IFS= read -r i; do
  order+=("$i")
done < <(for i in "${!tests[@]}"; do printf '%s %s\n' "${size_of[$i]}" "$i"; done |
  sort -k1,1nr -k2,2n | awk '{print $2}')
shard_of=()
shard_load=()
for ((s = 0; s < SHARDS; s++)); do
  shard_load[s]=0
done
for i in "${order[@]}"; do
  best=0
  for ((s = 1; s < SHARDS; s++)); do
    if (( shard_load[s] < shard_load[best] )); then
      best=$s
    fi
  done
  shard_of[i]=$best
  shard_load[best]=$(( shard_load[best] + size_of[i] ))
done

# 2. Bundle entries (require order = SPIN_TEST_INDEX order; each file's
#    `$spin_test_file` assignment is the macro's dispatch gate). Written
#    only when the content changes — a fresh mtime every run would
#    invalidate the cache boundary below. With --server-entry the same
#    entry starts the app server when SNAILS_TEST_SERVER=1; the test
#    helper loads before the branch so its top-level constants stay
#    visible to every case under spinel AOT.
mkdir -p "$BUILD_DIR"
entry_body=()
indent=""
for ((s = 0; s < SHARDS; s++)); do
  entry_body[s]="# generated by cli/spin-test.sh — do not edit"$'\n'
  entry_body[s]+=$'\n'
  entry_body[s]+='require_relative "../support/test_helper"'$'\n'
done
if (( SERVER_ENTRY )); then
  entry_body[0]+=$'\n'
  entry_body[0]+='if ENV["SNAILS_TEST_SERVER"] == "1"'$'\n'
  entry_body[0]+="  require_relative \"../../bin/$SERVER_TARGET.rb\""$'\n'
  entry_body[0]+='else'$'\n'
  indent="  "
fi
local_index=()
shard_next=()
for ((s = 0; s < SHARDS; s++)); do
  shard_next[s]=0
done
for i in "${!tests[@]}"; do
  path="${tests[$i]}"
  rel="${path#"$TEST_ROOT"/}"
  s="${shard_of[$i]}"
  local_index[i]="${shard_next[$s]}"
  entry_body[s]+="${indent}\$spin_test_file = ${local_index[$i]}"$'\n'
  entry_body[s]+="${indent}require_relative \"../$rel\""$'\n'
  shard_next[s]=$(( shard_next[s] + 1 ))
done
if (( SERVER_ENTRY )); then
  entry_body[0]+='end'$'\n'
fi
for ((s = 0; s < SHARDS; s++)); do
  if [[ ! -f ${entries[$s]} ]] || ! printf '%s' "${entry_body[$s]}" | cmp -s - "${entries[$s]}"; then
    printf '%s' "${entry_body[$s]}" > "${entries[$s]}"
  fi
done

# 3. Compile flags are owned by the pinned spinel (`spin flags`). The
#    test target has no manifest of its own — it compiles from the SPIN ROOT
#    so it SHARES the app's spin.toml (deps, allocator): one manifest for
#    the app and its test target. cwd is the spin root here.
# shellcheck disable=SC2016
flags_line="$( cd "$SPIN_ROOT" && spin flags )" || die '`spin flags` failed'
flags_line="${flags_line%%$'\n'*}"
flags_line="${flags_line#"${flags_line%%[![:space:]]*}"}"
flags_line="${flags_line%"${flags_line##*[![:space:]]}"}"
flags=()
if [[ -n $flags_line ]]; then
  read -r -a flags <<< "$flags_line"
fi

# 4. mtime cache: reuse a shard's bundle when it is newer than every source
#    that feeds it, the compiler, this runner, and its entry. A test file
#    invalidates only the shard that carries it; every other source (app,
#    core, helper, manifest) invalidates every shard. An entry is rewritten
#    only when its require list changes, so a REMOVED case file — which
#    leaves every source mtime alone — still invalidates the cache (a stale
#    bundle would dispatch the wrong file's cases).
spinel_path="$(command -v "$SPINEL" 2>/dev/null || true)"
shard_cached=()
for ((s = 0; s < SHARDS; s++)); do
  bundle="${bundles[$s]}"
  cached_s=0
  if (( NO_CACHE == 0 )) && [[ -f $bundle ]]; then
    cached_s=1
    while IFS= read -r source; do
      if [[ $source == "$TEST_ROOT"/*_test.rb ]]; then
        in_shard=0
        for i in "${!tests[@]}"; do
          if [[ ${tests[$i]} == "$source" ]]; then
            if [[ ${shard_of[$i]} == "$s" ]]; then
              in_shard=1
            fi
            break
          fi
        done
        if (( in_shard == 0 )); then
          continue
        fi
      fi
      cached_s=0
      break
    done < <(find "$SPIN_ROOT" -mindepth 1 \
      \( -name '.*' -o -name build -o -name vendor \) -prune -o \
      -type f \( -name '*.rb' -o -name '*.rbs' -o -name '*.c' -o -name '*.h' -o -name spin.toml \) \
      -newer "$bundle" -print)
    if [[ ! -f ${entries[$s]} || ${entries[$s]} -nt $bundle ]]; then
      cached_s=0
    fi
    if [[ -n $spinel_path && $spinel_path -nt $bundle ]]; then
      cached_s=0
    fi
    if [[ $RUNNER -nt $bundle ]]; then
      cached_s=0
    fi
  fi
  shard_cached[s]=$cached_s
done

# 5. Compile the shards whose cache missed, in parallel. The C-compile jobs
#    are divided across the concurrent shards so parallel compiles cannot
#    each claim every core.
pending=()
for ((s = 0; s < SHARDS; s++)); do
  if (( shard_cached[s] == 0 )); then
    pending+=("$s")
  fi
done
if (( ${#pending[@]} > 0 )); then
  mkdir -p "$BUILD_TEST"
  if (( SERVER_ENTRY )); then
    printf '[snails] compiling verification binary (server + %s case files)\n' "${#tests[@]}" >&2
  elif (( SHARDS == 1 )); then
    printf '[snails] compiling bundle (whole graph once): %s files\n' "${#tests[@]}" >&2
  else
    printf '[snails] compiling %s of %s bundles in parallel: %s files\n' \
      "${#pending[@]}" "$SHARDS" "${#tests[@]}" >&2
  fi
  shard_jobs=1
  if (( SHARDS > 1 )); then
    cpus="$(cpu_count)"
    shard_jobs=$(( cpus / SHARDS ))
    if (( shard_jobs < 1 )); then
      shard_jobs=1
    fi
    if (( shard_jobs > 16 )); then
      shard_jobs=16
    fi
  fi
  pids=()
  logs=()
  temps=()
  for s in "${pending[@]}"; do
    logs[s]="$BUILD_DIR/compile.$((s + 1)).log"
    temps[s]="${bundles[$s]}.tmp.$$"
    if (( SHARDS == 1 )); then
      ( cd "$SPIN_ROOT" && "$SPINEL" "${entries[$s]}" ${flags[@]+"${flags[@]}"} -O 1 --incremental -o "${temps[$s]}" ) >"${logs[$s]}" 2>&1 &
    else
      ( cd "$SPIN_ROOT" && "$SPINEL" "${entries[$s]}" ${flags[@]+"${flags[@]}"} -O 1 --incremental --jobs="$shard_jobs" -o "${temps[$s]}" ) >"${logs[$s]}" 2>&1 &
    fi
    pids[s]=$!
  done
  compile_fail=0
  for s in "${pending[@]}"; do
    if wait "${pids[$s]}"; then
      mv "${temps[$s]}" "${bundles[$s]}"
    else
      compile_fail=1
    fi
  done
  for s in "${pending[@]}"; do
    if [[ -s ${logs[$s]} ]]; then
      cat "${logs[$s]}" >&2
    fi
  done
  if (( compile_fail != 0 )); then
    for s in "${pending[@]}"; do
      rm -f "${temps[$s]}"
    done
    die "bundle compilation failed"
  fi
fi
for ((s = 0; s < SHARDS; s++)); do
  [[ -x ${bundles[$s]} ]] || die "bundle not found: ${bundles[$s]}"
done

# The gate compiles first, boots the bundle as the server, then runs the
# cases from the same cached entry. Printing only the paths on stdout keeps
# that handoff parseable while progress stays on stderr.
if (( BUILD_ONLY )); then
  for ((s = 0; s < SHARDS; s++)); do
    printf '%s\n' "${bundles[$s]}"
  done
  exit 0
fi

# 6. Run and diff per file. Each file gets a fresh process, and the
#    comparison uses stdout, the snapshot contract. stderr is forwarded as
#    diagnostics (a failure diff should not hide it), so a trace or a warning
#    never changes what a snapshot compares. cwd is the test dir, where
#    cases read their files by relative path, like a single `spin test`.
#    `selected` keeps each file's shard-local index (a filtered run still
#    dispatches through the same gate).
if (( ${#selected[@]} != ${#tests[@]} )); then
  printf '[snails] running %s of %s case files\n' "${#selected[@]}" "${#tests[@]}" >&2
fi
actual="$(mktemp "${TMPDIR:-/tmp}/spin-test.XXXXXX")"
trap 'rm -f "$actual"' EXIT
fails=0
for i in ${selected[@]+"${selected[@]}"}; do
  path="${tests[$i]}"
  expected="$path.expected"
  [[ -f $expected ]] || die "snapshot missing: $expected"

  s="${shard_of[$i]}"
  cached_note=""
  if (( shard_cached[s] == 1 )); then
    cached_note=" (cached)"
  fi
  # SNAILS_TEST_SERVER=0 pins the case process to the test branch even if the
  # caller exported the server selector for some other run.
  if ( cd "$TEST_ROOT" && SPIN_TEST_BUNDLE=1 SPIN_TEST_INDEX="${local_index[$i]}" SNAILS_TEST_SERVER=0 "${bundles[$s]}" ) >"$actual"; then
    :
  fi
  if cmp -s "$expected" "$actual"; then
    printf 'ok   %s%s\n' "${path##*/}" "$cached_note"
  else
    printf 'FAIL %s\n' "${path##*/}"
    printf '%s\n' '--- expected'
    cat "$expected"
    printf '%s\n' '--- actual'
    cat "$actual"
    fails=$(( fails + 1 ))
  fi
done

printf '%s/%s passed\n' "$(( ${#selected[@]} - fails ))" "${#selected[@]}"
(( fails == 0 )) || exit 1
