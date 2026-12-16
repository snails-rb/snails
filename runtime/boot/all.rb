require "base64"
require "json"

require_relative "shared/base"

require_relative "../action_dispatch"
require_relative "../action_controller"
require_relative "../active_job"
require_relative "../action_mailer"

require_relative "../tep/tep"

require_relative "../sqlx"
require_relative "../snails"

require_relative "../../config/database"
require_relative "../../config/application"
require_relative "../../config/routes"
require_relative "../../config/codegen"
require_relative "../../config/environment"
