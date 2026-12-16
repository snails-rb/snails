# Bin target detection for the app-target engines: the single source for the
# rule.
#
# A worker target is identified by the canonical entry require its stub carries
# (`require_relative "../main_worker"`), not by its file name: a server target
# may itself be named `<name>-worker.rb`, so the suffix alone is ambiguous.
# Only files that exist are targets.
#
# Sourced (never executed):
#   is_worker_target <file> — succeed when <file> is a worker bin entry
# shellcheck shell=bash

is_worker_target() {
  [[ -f $1 ]] && grep -Eq '^require_relative "\.\./main_worker"$' "$1"
}
