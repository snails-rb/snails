# Oneshot profile — the one-shot boot sequence.
#
# Loads the profile-shared core head and the oneshot process entry, then the
# app's own config: application settings, the codegen load lists, and the
# environment wiring last (so an app reopen of `Snails::Main` wins, exactly
# as in the `all` profile). There is no web slice, no database adapter, and
# no job queue in this profile; an app that needs the database selects a
# profile that loads it.
require "base64"
require "json"

require_relative "../snails/duration"
require_relative "../snails/date_and_time/calculations"
require_relative "../snails/time_zone"
require_relative "../ext"

require_relative "../snails/core"
require_relative "../snails/main/oneshot"

require_relative "../../config/application"
require_relative "../../config/codegen"
require_relative "../../config/environment"
