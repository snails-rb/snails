#!/bin/bash
# Regression test for the generator protocol bump gate
# (scripts/check-generator-protocol.sh).
#
# GENERATOR_PROTOCOL is hand-declared, so the bump must be enforced: a change
# to the generator contract without a bump in the same change fails here,
# and verify-pins can then trust the constant it reads from the pin.
#
# Usage: bash scripts/test-generator-protocol.sh
# Exit: 0=all cases pass, 1=failure.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHK="$ROOT/scripts/check-generator-protocol.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

pass=0
fail=0
chk() {
  if [[ $2 == "$3" ]]; then
    pass=$((pass + 1))
    echo "ok: $1"
  else
    fail=$((fail + 1))
    echo "FAIL: $1 (exit=$2 want $3)"
  fi
}

repo="$WORK/repo"
mkdir -p "$repo/runtime/snails" "$repo/cli" "$repo/scripts"
cp "$CHK" "$repo/scripts/check-generator-protocol.sh"
cat > "$repo/runtime/snails/version.rb" <<'RB'
module Snails
  GENERATOR_PROTOCOL = 1
end
RB
printf '#!/bin/bash\n' > "$repo/cli/gen-model-columns.sh"
printf 'x = 1\n' > "$repo/README.md"
git -C "$repo" init -q -b main
git -C "$repo" add -A
git -C "$repo" -c user.email=snails-test@example.com -c user.name="Snails Test" commit -q --no-verify -m base
base="$(git -C "$repo" rev-parse HEAD)"

# An unrelated change passes without a bump.
printf 'y = 2\n' >> "$repo/README.md"
git -C "$repo" add -A
git -C "$repo" -c user.email=snails-test@example.com -c user.name="Snails Test" commit -q --no-verify -m docs
bash "$repo/scripts/check-generator-protocol.sh" "$base" >/dev/null 2>&1
chk "an unrelated change passes" $? 0

# A generator-contract change without the bump is refused, naming the repair.
printf '# changed\n' >> "$repo/cli/gen-model-columns.sh"
git -C "$repo" add -A
git -C "$repo" -c user.email=snails-test@example.com -c user.name="Snails Test" commit -q --no-verify -m "generator change"
out="$(bash "$repo/scripts/check-generator-protocol.sh" "$base" 2>&1)"
chk "a contract change without the bump is refused" $? 1
if [[ $out == *"GENERATOR_PROTOCOL"* ]]; then match=0; else match=1; fi
chk "the refusal names the bump" "$match" 0

# Bumping the constant in the same range passes.
sed -i 's/^  GENERATOR_PROTOCOL = .*/  GENERATOR_PROTOCOL = 2/' "$repo/runtime/snails/version.rb"
git -C "$repo" add -A
git -C "$repo" -c user.email=snails-test@example.com -c user.name="Snails Test" commit -q --no-verify -m "bump protocol"
bash "$repo/scripts/check-generator-protocol.sh" "$base" >/dev/null 2>&1
chk "a contract change with the bump passes" $? 0

printf '%s passed, %s failed\n' "$pass" "$fail"
[[ $fail == 0 ]]
