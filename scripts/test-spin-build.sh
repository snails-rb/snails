#!/bin/bash
# Regression test for cli/spin-build.sh — single-target passthrough, parallel
# multi-target builds with the CPU budget split, native-cache warmup order,
# failure reporting, and output replay.
#
# Usage: bash scripts/test-spin-build.sh
# Exit: 0=all cases pass, 1=failure.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENGINE="$ROOT/cli/spin-build.sh"
WORK="$(mktemp -d)"
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT
cd "$WORK" || exit 1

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

FAKES="$WORK/fakes"
mkdir -p "$FAKES"
cat > "$FAKES/nproc" <<'SH'
#!/bin/bash
echo "${FAKE_NPROC:-4}"
SH
cat > "$FAKES/spin" <<'SH'
#!/bin/bash
printf '%s\n' "$*" >> "$SPIN_LOG"
if [[ ${1:-} == "flags" ]]; then
  echo "--flags-output"
  exit "${SPIN_FLAGS_RC:-0}"
fi
if [[ ${1:-} != "build" ]]; then
  echo "fake spin: unexpected invocation: $*" >&2
  exit 1
fi
if [[ ${SPIN_REQUIRE_BUILD_DIR:-} == 1 && ! -d build/bin ]]; then
  echo "fake spin: build/bin was not created before the target builds started" >&2
  exit 98
fi
shift
targets=()
while (($#)); do
  if [[ $1 == "--" ]]; then
    shift
    break
  fi
  targets+=("$1")
  shift
done
if ((${#targets[@]} == 0)); then
  for entry in bin/*.rb; do
    [[ -f $entry ]] || continue
    targets+=("$(basename "$entry" .rb)")
  done
fi
rc=0
for target in ${targets[@]+"${targets[@]}"}; do
  echo "fake build $target start"
  if [[ -n ${SPIN_FAIL_TARGET:-} && $target == "$SPIN_FAIL_TARGET" ]]; then
    echo "fake failure for $target" >&2
    rc=1
    continue
  fi
  if [[ -n ${SPIN_MARKERS:-} ]]; then
    : > "$SPIN_MARKERS/started-$target"
    tries=0
    count=0
    while ((tries < 50)); do
      count="$(ls "$SPIN_MARKERS"/started-* 2>/dev/null | wc -l | tr -d ' ')"
      ((count >= ${SPIN_WAIT_COUNT:-2})) && break
      sleep 0.1
      tries=$((tries + 1))
    done
    if ((count < ${SPIN_WAIT_COUNT:-2})); then
      echo "fake spin: $target waited for a peer that never started" >&2
      rc=99
    fi
  fi
  mkdir -p build/bin
  : > "build/bin/$target"
  echo "fake build $target done"
done
exit "$rc"
SH
chmod +x "$FAKES/nproc" "$FAKES/spin"

make_root() { # make_root <name> <target...>
  local dir="$WORK/$1"
  shift
  mkdir -p "$dir/bin"
  local target
  for target in "$@"; do
    : > "$dir/bin/$target.rb"
  done
  printf '%s' "$dir"
}

run_build() { # run_build <root> <log> <out> <err> [env assignments...]
  local root="$1" log="$2" out="$3" err="$4"
  shift 4
  env PATH="$FAKES:$PATH" SPIN_LOG="$log" "$@" \
    bash "$ENGINE" "$root" >"$out" 2>"$err"
}

# A single target keeps the exact `spin build` path: no parallel split, no
# target argument, and no native-cache prewarm.
solo="$(make_root solo solo)"
log="$WORK/solo.log"
run_build "$solo" "$log" "$WORK/solo.out" "$WORK/solo.err" FAKE_NPROC=4
chk "single target exits 0" $? 0
chk "single target calls spin build only" "$(cat "$log")" "build"
chk "single target produces the binary" "$([[ -f $solo/build/bin/solo ]] && echo yes || echo no)" "yes"

# Two targets run at the same time, after one `spin flags` warmup, keeping
# spin's own C compile worker count (no `--jobs` override).
dual="$(make_root dual server server-worker)"
log="$WORK/dual.log"
markers="$WORK/dual-markers"
mkdir -p "$markers"
run_build "$dual" "$log" "$WORK/dual.out" "$WORK/dual.err" \
  FAKE_NPROC=4 SPIN_MARKERS="$markers" SPIN_WAIT_COUNT=2 SPIN_REQUIRE_BUILD_DIR=1
chk "two targets exit 0" $? 0
chk "the shared build directory exists before the builds start" \
  "$([[ -d $dual/build/bin ]] && echo yes || echo no)" "yes"
chk "both targets started before either finished" \
  "$(find "$markers" -maxdepth 1 -name 'started-*' | wc -l | tr -d ' ')" "2"
chk "one warmup call runs before the builds" "$(head -n 1 "$log")" "flags"
chk "each target keeps spin's default C compile jobs" \
  "$(grep -cE '^build (server|server-worker)$' "$log")" "2"
chk "both target logs are replayed" \
  "$(grep -c '^fake build .* done$' "$WORK/dual.out")" "2"

# Two targets on a two-core host still run at the same time and keep the
# default C compile jobs.
log="$WORK/dual-low.log"
lowmarkers="$WORK/dual-low-markers"
mkdir -p "$lowmarkers"
run_build "$dual" "$log" "$WORK/dual-low.out" "$WORK/dual-low.err" \
  FAKE_NPROC=2 SPIN_MARKERS="$lowmarkers" SPIN_WAIT_COUNT=2
chk "two targets on two CPUs exit 0" $? 0
chk "both targets started before either finished on two CPUs" \
  "$(find "$lowmarkers" -maxdepth 1 -name 'started-*' | wc -l | tr -d ' ')" "2"
chk "a two-core host also keeps spin's default jobs" \
  "$(grep -cE '^build (server|server-worker)$' "$log")" "2"

# A one-core host keeps the sequential `spin build` path.
log="$WORK/dual-one.log"
run_build "$dual" "$log" "$WORK/dual-one.out" "$WORK/dual-one.err" FAKE_NPROC=1
chk "a one-core host exits 0" $? 0
chk "a one-core host calls plain spin build" "$(cat "$log")" "build"
chk "a one-core host builds both targets" \
  "$(grep -c '^fake build .* done$' "$WORK/dual-one.out")" "2"

# A failing target fails the engine, names the target, and still replays the
# other target's output.
log="$WORK/fail.log"
run_build "$dual" "$log" "$WORK/fail.out" "$WORK/fail.err" \
  FAKE_NPROC=4 SPIN_FAIL_TARGET=server-worker
chk "a failed target exits non-zero" $? 1
grep -q 'spin build failed for target server-worker' "$WORK/fail.err"
chk "the failed target is named" $? 0
grep -q 'fake failure for server-worker' "$WORK/fail.err"
chk "the failed target log is replayed" $? 0
grep -q 'fake build server done' "$WORK/fail.out"
chk "the successful target output is replayed" $? 0

# A failed native-cache warmup stops before any target build starts.
log="$WORK/flags-fail.log"
run_build "$dual" "$log" "$WORK/flags-fail.out" "$WORK/flags-fail.err" \
  FAKE_NPROC=4 SPIN_FLAGS_RC=1
chk "a failed warmup exits non-zero" $? 1
chk "a failed warmup starts no target build" "$(cat "$log")" "flags"

# A missing spin root is refused before looking for spin.
bash "$ENGINE" "$WORK/no-such-root" >"$WORK/missing.out" 2>&1
chk "a missing spin root exits 1" $? 1
grep -q 'spin root not found' "$WORK/missing.out"
chk "the missing root is named" $? 0

echo "$pass passed, $fail failed"
((fail == 0))
