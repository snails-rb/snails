# App-owned boot profile — one literal require, chosen at build time.
#
# `all` is the full boot sequence. A oneshot app selects `oneshot` here instead
# (or starts from `snails new --oneshot`).
require_relative "../snails-core/boot/all"
