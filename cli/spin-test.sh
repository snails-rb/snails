#!/bin/bash
# Test bundle runner — compile the test target and run each case file in
# its own process, diffing stdout against that file's `.expected` snapshot.
#
# Without selectors, every test/**/*_test.rb is required by one entry point
# and dispatched by ENV index, so the per-file snapshot contract and process
# isolation stay intact while the suite compiles once.
#
# With case files named (and no --server-entry), the runner compiles a
# selected entry that requires only those files. The unselected test files
# leave the program, so spinel's single-threaded frontend analyzes only the
# cases this run will execute — the development-loop fast path. The selected
# bundle keeps its own mtime cache per selection and compiler; the whole
# build shares spinel's unit cache (`--incremental`). A selected bundle is
# a preview; the full bundle remains the gate.
#
# The bundle is a verification target, not a release artifact: it compiles
# with spinel's unit cache so a test-only edit reuses the cached objects of
# the unchanged app graph. Production binaries stay release builds.
#
# With --server-entry the same binary also carries the app server: the entry
# starts it when SNAILS_TEST_SERVER=1, so the gate boots one compiled graph
# instead of building a separate server and test binary. The test helper is
# required unconditionally before that branch; requiring it inside the branch
# loses top-level constants such as SessionHelper under spinel AOT. That
# contract fixes the bundle: --server-entry never compiles a selected entry;
# named case files only filter which processes run.
#
# The gate lives in each case file (`Snails::Harness.file_selected?`). The
# selected entry numbers its own files; the full entry keeps the suite order.
# `spin test test/<file>` remains a plain one-file check when no bundle state
# is wanted — the test target has no manifest of its own, so it builds from
# the spin root and shares the app's spin.toml.
#
# The gate engine (`snails harness test`) invokes this from the core
# engine tree — the app tree carries no copy of it.
#
# usage: bash cli/spin-test.sh <app_root> [--no-cache] [--server-entry]
#        [--build-only] [<case file>...]
#   <app_root>     the spin root; test cases live under <app_root>/test
#   --no-cache     compile even when the bundle is newer than every source
#   --server-entry include the app server in the bundle (SNAILS_TEST_SERVER=1
#                  starts it); requires exactly one bin/*.rb target
#   --build-only   compile (or reuse) the bundle, print its path, and exit
#   <case file>    run only these case files; a path under the test dir
#                  or the spin root (no globbing, no basename matching —
#                  an unknown name fails). Without --server-entry this
#                  compiles a selected bundle; with --server-entry it only
#                  filters the run from the full server bundle. Omitted =
#                  the whole suite.
set -euo pipefail

die() {
  printf '[snails] %s\n' "$1" >&2
  exit 1
}

ENGINE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=targets.sh
source "$ENGINE_DIR/targets.sh"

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

usage="usage: bash cli/spin-test.sh <app_root> [--no-cache] [<case file>...]"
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
SELECT_DIR="$BUILD_DIR/selected"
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
GEN_CLI="$("$CLI" pins cli "$SPIN_ROOT" 2>/dev/null || true)"
[[ -n $GEN_CLI && -x $GEN_CLI ]] || GEN_CLI="$CLI"

"$GEN_CLI" gen-require-all "$SPIN_ROOT" >&2 || die "require-all generation failed (update the CLI if it predates bin/snails gen-require-all)"

# Model columns: the fixture's EnumWidget model carries generated readers
# and enum members, so the schema-derived file refreshes here too. A tree
# with no schema or model seeds the placeholder and stays a no-op.
"$GEN_CLI" gen-model-columns "$SPIN_ROOT" >&2 || die "model-columns generation failed (update the CLI if it predates bin/snails gen-model-columns)"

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
# `resolve_case_file`). Nothing is selected = the whole suite; the entry
# below still carries every file, so a selection changes only which
# processes run — the compiled bundle and its mtime cache stay valid.
NO_CACHE=0
SERVER_ENTRY=0
BUILD_ONLY=0
selectors=()
for arg in "$@"; do
  case $arg in
    --no-cache) NO_CACHE=1 ;;
    --server-entry) SERVER_ENTRY=1 ;;
    --build-only) BUILD_ONLY=1 ;;
    --) ;;
    *) selectors+=("$arg") ;;
  esac
done

# The server entry is the single non-worker bin/*.rb target `spin build`
# would compile. A worker target is a second compile root the test bundle
# never enters. The generated entry lives under <app_root>/test/build, so
# the target is reachable as ../../bin/<name>.rb only while the spin root is
# the app root.
if (( SERVER_ENTRY )); then
  [[ $SPIN_ROOT == "$APP_ROOT" ]] || die "--server-entry requires the spin root to be the app root (spin root $SPIN_ROOT, app root $APP_ROOT)"
  server_bins=()
  for candidate in "$SPIN_ROOT"/bin/*.rb; do
    [[ -f $candidate ]] || continue
    if is_worker_target "$candidate"; then
      continue
    fi
    server_bins+=("$candidate")
  done
  (( ${#server_bins[@]} == 1 )) || die "expected exactly one server bin/*.rb target (worker targets excluded): ${server_bins[*]:-none}"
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

# The selection key names the selected bundle's cache slot. A 64-bit slice
# of a SHA-256 tells a working session's selections apart, and the key input
# is the suite-relative file list in suite order — naming the same files in a
# different order reuses the same slot.
selection_hash() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum | cut -c1-16
  else
    shasum -a 256 | cut -c1-16
  fi
}

# Keep the selected-bundle cache bounded. Old selections are abandoned as
# the developer moves between files; eight slots cover a working session
# without letting the build tree grow without limit. `ls -1t` is portable to
# macOS, where GNU find's -printf is not available.
prune_selected_bundles() {
  local keep=8 name
  local -a names=()
  # shellcheck disable=SC2012  # the keys are SHA-256 hex, so one name per line is stable
  while IFS= read -r name; do
    if [[ $name == *.rb ]]; then
      continue
    fi
    names+=("$name")
  done < <(cd "$SELECT_DIR" && ls -1t)
  (( ${#names[@]} > keep )) || return 0
  for name in "${names[@]:keep}"; do
    # Bundle names are <selection key>.<compiler slot>; the entry keeps the
    # selection key alone, so strip the slot suffix to find it. A bundle
    # name from before the slot suffix has no dot and strips to itself.
    rm -f "$SELECT_DIR/$name" "$SELECT_DIR/${name%%.*}.rb"
  done
}

# Keep the current full-bundle slot and the previous compiler's. Builds
# under two pins alternate during a pin evaluation; two slots cover that
# flip without letting every historical compiler leave a bundle behind.
# The pre-slot fixed name matches the glob and prunes out with the rest.
prune_full_bundles() {
  local keep=2 name
  local -a names=()
  # shellcheck disable=SC2012  # slot names carry no whitespace; one name per line is stable
  while IFS= read -r name; do
    case $name in
      spin_test_bundle*) names+=("$name") ;;
    esac
  done < <(cd "$BUILD_TEST" && ls -1t)
  (( ${#names[@]} > keep )) || return 0
  for name in "${names[@]:keep}"; do
    rm -f "$BUILD_TEST/$name"
  done
}

# A named selection compiles its own entry unless the server entry owns one
# full binary. `selected` follows the suite order, so the entry keeps the
# same top-level side-effect order as the full bundle; only the case files
# that do not run leave the program.
SELECTED_BUNDLE=0
SELECT_KEY=""
if (( ${#selectors[@]} > 0 && SERVER_ENTRY == 0 )); then
  SELECTED_BUNDLE=1
  selected_paths=()
  for i in "${selected[@]}"; do
    selected_paths+=("${tests[$i]}")
  done
  SELECT_KEY="$(printf '%s\n' "${selected_paths[@]#"$TEST_ROOT"/}" | selection_hash)"
  ENTRY="$SELECT_DIR/$SELECT_KEY.rb"
  # BUNDLE joins the selection key with the compiler slot below, once the
  # compile flags (part of the slot input) have been resolved.
fi

# 1. Bundle entry (require order = SPIN_TEST_INDEX order; each file's
#    `$spin_test_file` assignment is the macro's dispatch gate). Written
#    only when the content changes — a fresh mtime every run would
#    invalidate the cache boundary below. With --server-entry the same
#    entry starts the app server when SNAILS_TEST_SERVER=1; the test
#    helper loads before the branch so its top-level constants stay
#    visible to every case under spinel AOT.
entry="# generated by cli/spin-test.sh — do not edit"$'\n'
entry+=$'\n'
if (( SELECTED_BUNDLE )); then
  entry_helper="../../support/test_helper"
  entry_prefix="../../"
  entry_indices=("${selected[@]}")
else
  entry_helper="../support/test_helper"
  entry_prefix="../"
  entry_indices=("${!tests[@]}")
fi
entry+="require_relative \"$entry_helper\""$'\n'
# A selected program can lose the route-action arms that the full suite's
# other case files used to widen; the fixture's dispatch backstop restores
# them. The file is optional so an app using this runner can bring its own.
if (( SELECTED_BUNDLE )) && [[ -f "$TEST_ROOT/support/dispatch_backstop.rb" ]]; then
  entry+='require_relative "../../support/dispatch_backstop"'$'\n'
fi
indent=""
if (( SERVER_ENTRY )); then
  entry+=$'\n'
  entry+='if ENV["SNAILS_TEST_SERVER"] == "1"'$'\n'
  entry+="  require_relative \"../../bin/$SERVER_TARGET.rb\""$'\n'
  entry+='else'$'\n'
  indent="  "
fi
i=0
for index in "${entry_indices[@]}"; do
  path="${tests[$index]}"
  rel="${path#"$TEST_ROOT"/}"
  entry+="${indent}\$spin_test_file = $i"$'\n'
  entry+="${indent}require_relative \"$entry_prefix$rel\""$'\n'
  i=$(( i + 1 ))
done
if (( SERVER_ENTRY )); then
  entry+='end'$'\n'
fi
mkdir -p "$(dirname "$ENTRY")"
if [[ ! -f $ENTRY ]] || ! printf '%s' "$entry" | cmp -s - "$ENTRY"; then
  printf '%s' "$entry" > "$ENTRY"
fi

# 2. Compile flags are owned by the pinned spinel (`spin flags`). The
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

# 3. Compiler slot: the bundle name carries a hash of the resolved
#    compiler path, its `--version` output, and the compile flags, so
#    switching SPINEL_REV (or SPINEL, or PATH) selects a different slot
#    instead of reusing a bundle the previous compiler built. Mtime
#    alone cannot show that change: the toolchain materializes by
#    copying with preserved mtimes, and the copy can predate the bundle.
#    A compiler whose version cannot be read gets a per-run slot, so it
#    compiles every run rather than ever hitting another compiler's
#    bundle. The previous slot stays on disk, so flipping a pin back
#    reuses its bundle; the prune helpers above keep the counts bounded.
spinel_path="$(command -v "$SPINEL" 2>/dev/null || true)"
spinel_version=""
if [[ -n $spinel_path ]]; then
  spinel_version="$("$spinel_path" --version 2>/dev/null || true)"
fi
if [[ -n $spinel_path && -n $spinel_version ]]; then
  compiler_slot="$(printf '%s\n%s\n%s\n' "$spinel_path" "$spinel_version" "$flags_line" | selection_hash)"
else
  compiler_slot="$$"
fi
if (( SELECTED_BUNDLE )); then
  BUNDLE="$SELECT_DIR/$SELECT_KEY.$compiler_slot"
else
  BUNDLE="$BUILD_TEST/spin_test_bundle.$compiler_slot"
fi

#    Within a slot, reuse the bundle when it is newer than every source,
#    the compiler, this runner, and the generated entry. The entry is
#    rewritten only when its require list changes, so a REMOVED case
#    file — which leaves every source mtime alone — still invalidates
#    the cache (a stale bundle would dispatch the wrong file's cases).
#    The source scan is whole-tree on purpose: an edit to an unselected
#    test file still invalidates the selected bundle. The cache is a
#    convenience, not a correctness boundary, so it does not guess the
#    require closure.
cached=0
if [[ -f $BUNDLE && $NO_CACHE -eq 0 ]]; then
  newer_source="$(find "$SPIN_ROOT" -mindepth 1 \
    \( -name '.*' -o -name build -o -name vendor \) -prune -o \
    -type f \( -name '*.rb' -o -name '*.rbs' -o -name '*.c' -o -name '*.h' -o -name spin.toml \) \
    -newer "$BUNDLE" -print -quit)"
  entry_newer=0
  [[ ! -f $ENTRY || ! $ENTRY -nt $BUNDLE ]] || entry_newer=1
  spinel_newer=0
  [[ -z $spinel_path || ! $spinel_path -nt $BUNDLE ]] || spinel_newer=1
  runner_newer=0
  [[ ! $RUNNER -nt $BUNDLE ]] || runner_newer=1
  if [[ -z $newer_source && $entry_newer -eq 0 && $spinel_newer -eq 0 && $runner_newer -eq 0 ]]; then
    cached=1
  fi
fi

if (( cached == 0 )); then
  mkdir -p "$(dirname "$BUNDLE")"
  if (( SERVER_ENTRY )); then
    printf '[snails] compiling verification binary (server + %s case files)\n' "${#tests[@]}" >&2
  elif (( SELECTED_BUNDLE )); then
    printf '[snails] compiling selected bundle: %s case files\n' "${#selected[@]}" >&2
  else
    printf '[snails] compiling bundle (whole graph once): %s files\n' "${#tests[@]}" >&2
  fi
  ( cd "$SPIN_ROOT" && "$SPINEL" "$ENTRY" ${flags[@]+"${flags[@]}"} -O 1 --incremental -o "$BUNDLE" ) ||
    die "bundle compilation failed"
  if (( SELECTED_BUNDLE )); then
    prune_selected_bundles
  else
    prune_full_bundles
  fi
fi
[[ -x $BUNDLE ]] || die "bundle not found: $BUNDLE"

# The gate compiles first, boots the bundle as the server, then runs the
# cases from the same cached entry. Printing only the path on stdout keeps
# that handoff parseable while progress stays on stderr.
if (( BUILD_ONLY )); then
  printf '%s\n' "$BUNDLE"
  exit 0
fi

# 4. Run and diff per file. Each file gets a fresh process, and the
#    comparison uses stdout, the snapshot contract. stderr is forwarded as
#    diagnostics (a failure diff should not hide it), so a trace or a warning
#    never changes what a snapshot compares. cwd is the test dir, where
#    cases read their files by relative path, like a single `spin test`.
#    The selected entry numbers its own files; the full entry keeps the
#    suite index (a filtered server-entry run still dispatches through the
#    same gate).
total_cases="${#tests[@]}"
if (( SELECTED_BUNDLE )); then
  total_cases="${#selected[@]}"
fi
if (( ${#selected[@]} != total_cases )); then
  printf '[snails] running %s of %s case files\n' "${#selected[@]}" "$total_cases" >&2
fi
cached_note=""
if (( cached == 1 )); then
  cached_note=" (cached)"
fi
actual="$(mktemp "${TMPDIR:-/tmp}/spin-test.XXXXXX")"
trap 'rm -f "$actual"' EXIT
fails=0
entry_index=0
for i in ${selected[@]+"${selected[@]}"}; do
  path="${tests[$i]}"
  expected="$path.expected"
  [[ -f $expected ]] || die "snapshot missing: $expected"

  if (( SELECTED_BUNDLE )); then
    dispatch_index="$entry_index"
    entry_index=$(( entry_index + 1 ))
  else
    dispatch_index="$i"
  fi

  # SNAILS_TEST_SERVER=0 pins the case process to the test branch even if the
  # caller exported the server selector for some other run.
  if ( cd "$TEST_ROOT" && SPIN_TEST_BUNDLE=1 SPIN_TEST_INDEX="$dispatch_index" SNAILS_TEST_SERVER=0 "$BUNDLE" ) >"$actual"; then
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
