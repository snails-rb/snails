# The pre-build generator step: the single sequence every build runs before
# `spin build`.
#
# spinel is AOT: it analyses the require graph statically, so the folder-wide
# require list, the route path helpers, the model column map, and the form
# reader modules must be regenerated from the tree as it stands before each
# compile. A build that skips this step compiles stale output from the
# previous run: a new controller missing from gen/controllers.rb fails at
# runtime with a NameError instead of failing the build.
#
# This used to live in each app's bin/test and bin/dev wrappers, so
# `snails harness test` — the engine those wrappers call and CI invokes
# directly — built a stale tree when run on its own. It now lives here, next
# to the build it gates.
#
# Sourced (never executed) — defines run_generators.
# shellcheck shell=bash

# run_generators <cli> <app_root> — refresh gen/* from the app's sources.
# The order follows the boot chain: the require-all lists come first because
# they determine which files the other two generators parse. Writes happen
# only when content changes, so an unchanged tree costs nothing and source
# mtimes (which the harness bundle cache uses) stay the same. A generator's
# non-zero exit stops the caller; the build must not run against a
# half-regenerated tree.
#
# The generators themselves run from the pinned tree's CLI (`pin-cli`):
# the caller assembles the pin (sync) before this step, so the generator
# generation always matches the runtime generation it emits code for. An
# ambient CLI older than the pin would silently omit members it does not
# know; verify-pins refuses that pairing before this step runs, and the
# pin-tree resolution removes the pairing entirely. When no assembly is
# present yet (or the CLI predates pin-cli), the caller's CLI is used.
run_generators() { # <cli> <app_root>
  local cli="$1" app_root="$2" gen_cli=""
  gen_cli="$("$cli" pin-cli "$app_root" 2>/dev/null || true)"
  [[ -n $gen_cli && -x $gen_cli ]] || gen_cli="$cli"
  "$gen_cli" gen-require-all "$app_root"
  # The oneshot profile has no route table; the helper generator reads
  # config/routes.rb, so it runs only when the app declares routes.
  if [[ -f "$app_root/config/routes.rb" ]]; then
    "$gen_cli" gen-route-helpers "$app_root"
  fi
  "$gen_cli" gen-model-columns "$app_root"
  "$gen_cli" gen-form-readers "$app_root"
}
