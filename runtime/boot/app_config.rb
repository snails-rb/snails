# Shared app config tail — the app contract files every serving profile
# loads last, in the `all` profile's order: the last require
# (`config/environment.rb`) still wins app reopenings. The oneshot profile
# loads its own shorter tail and does not require this file.
require_relative "../../config/database"
require_relative "../../config/application"
require_relative "../../config/routes"
require_relative "../../config/codegen"
require_relative "../../config/environment"
