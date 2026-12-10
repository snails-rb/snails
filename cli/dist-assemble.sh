#!/bin/bash
# Dist tree assembly — the one place that builds the published dist
# layout from a git revision: the core paths at the revision, a REV
# file naming it, and stamped version metadata. publish-dist publishes this
# tree as a release asset; the git pin source (SNALS_SOURCE="git")
# assembles the same tree locally from a clone, so both channels vendor
# a byte-identical tree for a revision.
#
# Sourced only — defines functions, executes nothing.
# shellcheck shell=bash

# DIST_CORE_PATHS — the paths a dist tree carries, plus the generated
# REV file. A revision that lacks any of them is not a dist revision.
DIST_CORE_PATHS=(runtime cli scaffold bin pins.toml LICENSE)

# assemble_dist_tree <repo> <rev> <version-label> <stage-dir> — archive
# DIST_CORE_PATHS at rev into stage-dir, write REV (the full rev), and
# stamp runtime/snails/version.rb with the label and rev. The caller
# checks the rev carries the paths first: its own message names the
# missing path. Returns 0 on success, 1 when the archive fails, 2 when
# the stamped metadata does not verify (the revision's metadata format
# changed, or runtime/snails/version.rb is missing).
assemble_dist_tree() {
  local repo="$1" rev="$2" version_value="$3" stage="$4" version_file
  git -C "$repo" archive --format=tar "$rev" -- "${DIST_CORE_PATHS[@]}" | tar -x -C "$stage" || return 1
  printf '%s\n' "$rev" > "$stage/REV"
  version_file="$stage/runtime/snails/version.rb"
  awk -v version="$version_value" -v rev="$rev" '
    /^[[:space:]]*VERSION = / { print "  VERSION = \"" version "\""; next }
    /^[[:space:]]*REV = /     { print "  REV = \"" rev "\""; next }
    { print }
  ' "$version_file" > "$version_file.tmp" || return 2
  mv "$version_file.tmp" "$version_file"
  grep -Fqx "  VERSION = \"$version_value\"" "$version_file" &&
    grep -Fqx "  REV = \"$rev\"" "$version_file" || return 2
}
