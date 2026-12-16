# Server profile — the shared boot head and app config tail around the
# serving entry: the full tep stack, sqlx, and the snails umbrella (queue,
# health controller, route DSL, dispatch, and server entry).
require_relative "base"

require_relative "../tep/tep"

require_relative "../sqlx"
require_relative "../snails"

require_relative "app_config"
