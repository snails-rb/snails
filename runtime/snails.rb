# Entry index for the `Snails` global, the app-facing façade. This file owns the
# load order of the one-concept-per-file modules under snails/.
#
# The profile-shared head lives in `snails/core.rb` (loaded first, so
# `logger` precedes the files that reopen it and `application` precedes the
# app's config/application.rb reopen). The queue layer, routing surface, and
# process entry load last: they open `Sqlx::Base`, `ActiveJob::Base`, and
# `ActionController::API`, which boot loads before this file.
require_relative "snails/core"

require_relative "snails/queue/job"
require_relative "snails/queue/occurrence"
require_relative "snails/queue/prune_job"
require_relative "snails/health_controller"
require_relative "snails/route_dsl"
require_relative "snails/main"
