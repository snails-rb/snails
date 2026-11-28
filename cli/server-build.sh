#!/bin/bash
# Server-build freshness — decide whether the existing executable is newer
# than every server compile input.
#
# spin build's freshness scan includes harness/test, so a test-only edit would
# rebuild the server. The harness engines call this first and leave test-target
# edits to the bundle runner. Remove the call when spin scopes build inputs by
# target.
#
# Sourced (never executed) — defines server_build_is_current.
# shellcheck shell=bash

# server_build_is_current <spin_root> <name> <bin>
# True when <bin> is executable, in release mode, and newer than every server
# compile input: project sources and the compiler/runtime prerequisites.
# A manifest with dependencies or native packages has inputs outside the tree
# scan, so it always builds.
server_build_is_current() { # <spin_root> <name> <bin>
  local spin_root="$1" name="$2" bin="$3" mode_file newer deps dep
  [[ -x $bin ]] || return 1
  [[ -z ${SPIN_DEBUG:-} ]] || return 1
  mode_file="$spin_root/build/bin/.$name.mode"
  [[ -f $mode_file && "$(cat "$mode_file")" == "release" ]] || return 1
  if grep -qE '^\[(dependencies|native)\]' "$spin_root/spin.toml"; then
    return 1
  fi
  newer="$(find "$spin_root" -mindepth 1 \
    \( -name build -o -name vendor -o -name harness -o -name tmp -o -name storage -o -name '.*' \) \
    -prune -o -type f \
    \( -name '*.rb' -o -name '*.rbs' -o -name '*.c' -o -name '*.h' -o -name spin.toml \) \
    -newer "$bin" -print -quit)"
  [[ -z $newer ]] || return 1
  deps="$( cd "$spin_root" && spin flags --deps 2>/dev/null )" || return 1
  while IFS= read -r dep; do
    [[ -z $dep || ! -f $dep ]] && continue
    [[ $dep -nt $bin ]] && return 1
  done <<< "$deps"
  return 0
}
