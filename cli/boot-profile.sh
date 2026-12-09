#!/bin/bash
# Boot profile detection for the app-target engines: the single source for
# the rule.
#
# The boot profile is the app's own config/boot.rb — one anchored
# require_relative of a core boot profile file. Only anchored require lines
# are read, so a comment that mentions a profile does not confuse detection.
# Extraction is shared: the engines gate on `boot_profile_for`, while
# verify-scaffold uses `boot_profile_extract` and keeps its own
# error-accumulation report.
#
# Sourced (never executed):
#   boot_profile_extract <file> — print the profile name of each anchored
#     selection line in <file> (one per line; empty when none match)
#   boot_profile_for <app_root> — print the selected profile name (`all`,
#     `oneshot`, …); if the selection is missing, ambiguous, or names no
#     vendored boot file, print a message on stderr and return 2.
# shellcheck shell=bash

BOOT_PROFILE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=vendor-dir.sh
source "$BOOT_PROFILE_DIR/vendor-dir.sh"

boot_profile_extract() {
  local file="$1"
  local pattern="^require_relative \"\\.\\./($SNAILS_VENDOR_DIR|runtime)/boot/([A-Za-z0-9_]+)\""
  [[ -f $file ]] || return 0
  grep -E "$pattern" "$file" | sed -E 's|.*boot/([A-Za-z0-9_]+).*$|\1|' || true
}

boot_profile_for() {
  local app_root="$1"
  local file="$app_root/config/boot.rb"
  if [[ ! -f $file ]]; then
    echo "[snails] no config/boot.rb under $app_root — the boot entry requires the app-owned profile selection; run: snails sync $app_root to seed it" >&2
    return 2
  fi
  local names count
  names="$(boot_profile_extract "$file")"
  count="$(printf '%s\n' "$names" | grep -c . || true)"
  if [[ $count != 1 ]]; then
    echo "[snails] $file must select exactly one boot profile with require_relative \"../$SNAILS_VENDOR_DIR/boot/<profile>\"" >&2
    return 2
  fi
  if [[ ! -f $app_root/$SNAILS_VENDOR_DIR/boot/$names.rb && ! -f $app_root/runtime/boot/$names.rb ]]; then
    echo "[snails] unknown boot profile: $names (no $SNAILS_VENDOR_DIR/boot/$names.rb under $app_root) — run: snails sync $app_root to vendor the core, or fix $file" >&2
    return 2
  fi
  printf '%s' "$names"
}
