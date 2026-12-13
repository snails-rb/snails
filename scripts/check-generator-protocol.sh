#!/bin/bash
# Generator protocol bump gate.
#
# GENERATOR_PROTOCOL (runtime/snails/version.rb) is a hand-declared constant:
# the generation of generated-code contract a core revision expects. If a
# change touches the generator contract — a generator script, the emitted
# runtime APIs, or the form reader surface the generators emit calls into —
# without bumping the constant in the same change, verify-pins cannot tell
# a stale CLI from a current one and the failure this gate exists to prevent
# (silent omission by an older generator) can recur. This check makes the
# bump part of the same commit instead of relying on memory.
#
# Usage: bash scripts/check-generator-protocol.sh [<base-rev>]
# Without an argument the base is the merge-base with the upstream branch
# (origin/main when there is none). Exit: 0 = no contract change, or the
# protocol changed alongside it · 1 = contract changed, protocol did not ·
# 2 = base revision could not be determined.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
base="${1:-}"
if [[ -z $base ]]; then
  upstream="$(git -C "$ROOT" rev-parse --abbrev-ref '@{upstream}' 2>/dev/null || true)"
  [[ -n $upstream ]] || upstream="origin/main"
  base="$(git -C "$ROOT" merge-base HEAD "$upstream" 2>/dev/null || true)"
fi
[[ -n $base ]] || {
  echo "[check-generator-protocol] cannot determine the base revision — pass it explicitly: bash scripts/check-generator-protocol.sh <base-rev>" >&2
  exit 2
}

protocol_at() {
  local value=""
  value="$(git -C "$ROOT" show "$1:runtime/snails/version.rb" 2>/dev/null | sed -n 's/^  GENERATOR_PROTOCOL = \([0-9][0-9]*\)$/\1/p' | head -n1)"
  printf '%s' "${value:-0}"
}

# The generated-code contract surface: every generator engine, the runner
# that sequences them, and the runtime APIs generated code calls.
pattern='^cli/gen-[^/]+\.(sh|awk)$|^cli/generators\.sh$|^runtime/sqlx/(enum|row)\.rb$|^runtime/snails/form(\.rb|/)'
changed="$(git -C "$ROOT" diff --name-only "$base" HEAD)"
hits="$(printf '%s\n' "$changed" | grep -E "$pattern" || true)"
if [[ -z $hits ]]; then
  echo "[check-generator-protocol] no generator-contract files changed since ${base:0:7}"
  exit 0
fi

before="$(protocol_at "$base")"
after="$(protocol_at HEAD)"
if [[ $before == "$after" ]]; then
  echo "[check-generator-protocol] generator-contract files changed without a GENERATOR_PROTOCOL bump (${before} -> ${after}):" >&2
  printf '  %s\n' $hits >&2
  echo "bump GENERATOR_PROTOCOL in runtime/snails/version.rb in the same commit (see the constant's comment for what counts)" >&2
  exit 1
fi
echo "[check-generator-protocol] ok (protocol ${before} -> ${after})"
