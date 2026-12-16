# Worker profile — the out-of-process job runner.
#
# Loads the same app closure as the `all` profile minus the serving entry:
# there is no HTTP server or dispatch pipeline in this graph, because the
# worker process never listens. The route table still loads — job code
# resolves route identity through `Snails::Main.routes_for` — but nothing
# here dispatches a request. `tep/net` is the one tep
# slice loaded — with the socket bindings it carries the process signal
# handlers the worker entry polls; nothing binds a port. The app's own
# config loads last exactly as in `all`, so app settings and worker-specific
# `Snails::Main::Worker` overrides still win; a server-entry `Snails::Main`
# override does not replace the worker entry. The worker entry file requires
# this profile directly; it is not selected through the app-owned
# `config/boot.rb`.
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

require_relative "../tep/net"

require_relative "../sqlx"
require_relative "../snails/core"
require_relative "../snails/queue"
require_relative "../snails/health_controller"
require_relative "../snails/route_dsl"
require_relative "../snails/main/routes"
require_relative "../snails/main/database"
require_relative "../snails/main/worker"

require_relative "../../config/database"
require_relative "../../config/application"
require_relative "../../config/routes"
require_relative "../../config/codegen"
require_relative "../../config/environment"
