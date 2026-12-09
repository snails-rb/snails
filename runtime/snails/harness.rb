# The app-agnostic test harness: a real-HTTP client, assertions, per-case DB
# isolation, an explicit case runner, and the oneshot subprocess case base.
#
# Split by concern under harness/: response, client, integration_test,
# oneshot_test, runner. This index loads them in order.
#
# It stays off the app boot order, so the server binary never compiles it;
# fixtures, record accessors, and seeds belong to the app.
require "net/http"
require "open3"
require "uri"
require "json"
# The DB wiring in harness/runner.rb needs the DB adapter
# (`Sqlx::Database`). The harness target requires ../runtime/boot before
# this file, and the boot order loads the app's config/database.rb, so it
# is in the graph by then.

require_relative "harness/response"
require_relative "harness/client"
require_relative "harness/integration_test"
require_relative "harness/oneshot_test"
require_relative "harness/runner"
