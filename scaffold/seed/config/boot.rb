# App-owned boot profile — one literal require, chosen at build time.
#
# `all` is the full boot sequence. A batch app selects `batch` here instead
# (or starts from `snails new --profile=batch`).
require_relative "../snails-core/boot/all"
