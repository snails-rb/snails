# Shared boot head — the slice every serving profile loads first.
#
# Both the `all` and `worker` profiles run the app closure, so the package,
# time, extension, and action slices load identically before the profiles
# diverge (the server entry and tep stack versus the worker entry). Keep
# this file free of profile-specific requires: a slice belongs here only
# when every profile that loads it needs it in the same order.
require "base64"
require "json"

require_relative "../snails/duration"
require_relative "../snails/date_and_time/calculations"
require_relative "../snails/time_zone"
require_relative "../ext"

require_relative "../action_dispatch"
require_relative "../action_controller"
require_relative "../active_job"
require_relative "../action_mailer"
