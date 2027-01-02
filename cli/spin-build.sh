#!/bin/bash
# Build every bin/*.rb target in a spin root.
#
# Engine used by the app build paths (cli/build-binary.sh, cli/harness-dev.sh,
# cli/harness-test.sh, and the generated Dockerfile). `spin build` compiles
# its targets one after another; each target is a separate whole-program
# compile whose analysis and code generation run on one core while its C
# compilation fans out. Running one `spin build <target>` per target lets one
# target's single-core phase overlap the others, so multi-target apps
# (server + worker) finish sooner without changing what spin produces.
#
# Each target keeps spin's own C compile worker count (spinel auto-splits a
# large generated C unit across the host's CPUs). Lowering `--jobs` per
# target to divide cores made each target's C compile slower than the
# contention it avoided, so the engine leaves the default and lets the OS
# schedule the targets. The native package cache is warmed once with
# `spin flags` before the builds start: two cold `spin build` processes
# would otherwise compile the same package objects into the shared cache at
# the same time.
#
# Assumes `spin` is on PATH with the project's pinned toolchain (the callers
# resolve it before invoking this engine).
#
# Usage: cli/spin-build.sh [<spin_root>]
set -euo pipefail

usage() {
  echo "usage: cli/spin-build.sh [<spin_root>]" >&2
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
esac
if (($# > 1)); then
  usage
  exit 2
fi
ROOT="${1:-$PWD}"
[[ -d $ROOT ]] || { echo "[snails] spin root not found: $ROOT" >&2; exit 1; }
ROOT="$(cd "$ROOT" && pwd)"

command -v spin >/dev/null 2>&1 || {
  echo "[snails] spin not found — put the pinned toolchain on PATH before building" >&2
  exit 1
}

targets=()
target_count=0
for entry in "$ROOT"/bin/*.rb; do
  [[ -f $entry ]] || continue
  targets+=("$(basename "$entry" .rb)")
  target_count=$((target_count + 1))
done

cpu_count() {
  local count=""
  if command -v nproc >/dev/null 2>&1; then
    count="$(nproc 2>/dev/null || true)"
  elif command -v sysctl >/dev/null 2>&1; then
    count="$(sysctl -n hw.ncpu 2>/dev/null || true)"
  fi
  [[ $count =~ ^[1-9][0-9]*$ ]] || count=1
  printf '%s' "$count"
}

CPU="$(cpu_count)"
if (( target_count < 2 || CPU < 2 )); then
  cd "$ROOT"
  exec spin build
fi

# Warm the shared native package cache in one process before the parallel
# builds can race on the same object files. stdout is the compiler-flag
# string for external builds; stderr carries any native build progress.
( cd "$ROOT" && spin flags >/dev/null )

# spin creates build/bin with an existence check before mkdir; two processes
# starting together race there and the loser fails with EEXIST. Create the
# shared output directory first.
mkdir -p "$ROOT/build/bin"

work="$(mktemp -d "${TMPDIR:-/tmp}/snails-spin-build.XXXXXX")"
pids=()
names=()
launched=0
cleanup() {
  local i=0 pid
  while (( i < launched )); do
    pid="${pids[$i]}"
    if [[ -n $pid ]]; then
      kill "$pid" 2>/dev/null || true
    fi
    i=$((i + 1))
  done
  rm -rf "$work"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

for target in ${targets[@]+"${targets[@]}"}; do
  names+=("$target")
  (
    cd "$ROOT" && spin build "$target"
  ) >"$work/$target.out" 2>"$work/$target.err" &
  pids+=("$!")
  launched=$((launched + 1))
done

status=0
i=0
while (( i < launched )); do
  rc=0
  wait "${pids[$i]}" || rc=$?
  pids[i]=""
  name="${names[$i]}"
  if [[ -s "$work/$name.out" ]]; then
    cat "$work/$name.out"
  fi
  if [[ -s "$work/$name.err" ]]; then
    cat "$work/$name.err" >&2
  fi
  if (( rc != 0 )); then
    echo "[snails] spin build failed for target $name (exit $rc)" >&2
    status=1
  fi
  i=$((i + 1))
done
exit "$status"
