# frozen_string_literal: true

# Framework version metadata — the version and revision of the core that is
# actually running. `publish-dist.sh` rewrites the two constants when it
# packages a release; `sync` copies the vendored file, so the values name the
# code in the binary rather than the app's pin declaration. A checkout sync
# writes the resolved revision into the app's vendored copy.
module Snails
  # The core version: a release tag (`v0.20.0`) or a full commit revision for
  # an edge pin. `"unknown"` in a checkout that was never written.
  VERSION = "unknown"

  # The exact core revision, full 40-hex when known.
  REV = "unknown"

  # The generation of the generated-code contract this revision expects:
  # what the generators read from app sources and which runtime APIs the
  # generated code may call. `verify-pins` compares the pin's generation
  # with the CLI's supported generation and refuses before any generator
  # runs when the CLI is older, instead of letting it omit members it does
  # not know. Bump this in the same commit whenever the generator input
  # format changes, the generated code starts calling a newer runtime API,
  # or a new declaration kind must be read. Revisions before this constant
  # existed read as generation 0.
  GENERATOR_PROTOCOL = 1

  # the framework version the running core was packaged from.
  #
  # @return [String] the release tag or revision, `"unknown"` when not written
  def self.version
    VERSION
  end

  # the exact framework revision the running core was packaged from.
  #
  # @return [String] the full commit revision, `"unknown"` when not written
  def self.rev
    REV
  end
end
