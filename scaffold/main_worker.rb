# App entry — the worker binary's main.rb.
#
# The boot profile (snails-core/boot/worker) and the shared entry behavior
# (`Snails::Main`: database, executor, loop supervision) are core-owned and
# vendored with snails-core/, so a fix reaches every app through SNALS_REV.
# App-specific `Snails::Main` overrides go in config/environment.rb, which
# boot requires last (the last definition wins).
#
# Canonical copy: scaffold/main_worker.rb. Sync compares this file byte-for-byte.
require_relative "snails-core/boot/worker"

Snails::Main.start
