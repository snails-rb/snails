#!/bin/bash
# Boot profile detection for the app-target engines: the single source for
# the rule.
#
# The boot profile is the app's own config/boot.rb — one anchored
# require_relative of a core boot profile file. Only anchored require lines
# are read, so a comment that mentions a profile does not confuse detection.
#
# Sourced (never executed):
#   boot_profile_for <app_root> — print the profile name (`all`, `oneshot`, …);
#   if the selection is missing or ambiguous, print a message on stderr and
#   return 2.
# shellcheck shell=bash

BOOT_PROFILE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=vendor-dir.sh
source "$BOOT_PROFILE_DIR/vendor-dir.sh"

boot_profile_for() {
  local app_root="$1"
  local file="$app_root/config/boot.rb" matches count pattern
  pattern="^require_relative \"\\.\\./($SNAILS_VENDOR_DIR|runtime)/boot/([A-Za-z0-9_]*)\""
  if [[ ! -f $file ]]; then
    echo "[snails] no config/boot.rb under $app_root — the boot entry requires the app-owned profile selection; run: snails sync $app_root to seed it" >&2
    return 2
  fi
  matches="$(grep -E "$pattern" "$file" || true)"
  count="$(printf '%s\n' "$matches" | grep -c . || true)"
  if [[ $count != 1 ]]; then
    echo "[snails] $file must select exactly one boot profile with require_relative \"../$SNAILS_VENDOR_DIR/boot/<profile>\"" >&2
    return 2
  fi
  printf '%s' "$matches" | sed -E 's|.*boot/([A-Za-z0-9_]*).*$|\1|'
}
