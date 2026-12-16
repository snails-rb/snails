# App entry — the worker binary's main.rb.
#
# The boot profile (snails-core/boot/worker) and the worker entry contract
# (`Snails::Main::Worker`: database, executor, loop supervision) are
# core-owned and vendored with snails-core/, so a fix reaches every app through
# SNALS_REV. Worker-specific overrides go in config/environment.rb, which boot
# requires last (the last definition wins); a `Snails::Main` override belongs
# to the server entry and does not replace `Snails::Main::Worker.start`.
#
# Canonical copy: scaffold/main_worker.rb. Sync compares this file byte-for-byte.
require_relative "snails-core/boot/worker"

Snails::Main::Worker.start
