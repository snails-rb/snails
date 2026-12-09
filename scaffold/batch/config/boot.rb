# App-owned boot profile — one literal require, chosen at build time.
#
# `batch` is the one-shot boot sequence: no web server, no database, no job
# queue. The app's work runs once from `Snails::Main.batch_run` (defined in
# config/environment.rb) and the process exits with its status.
require_relative "../snails-core/boot/batch"
