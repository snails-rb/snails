# App settings — one reader per setting, read through `Snails.app.<name>`.
#
# The method name tells you how the reader behaves:
#   name             optional, or has a default (nil means "not set")
#   name!            required (raises when the value is missing)
#   name?            boolean feature flag
#   name_configured? true when both values of an optional feature are present
#
# Read `ENV` here. Convert the value to the type your app uses, and put the
# default in the method. App code reads its settings from `Snails.app`, never
# from `ENV`. Environment-dependent wiring (time zone, job queue, mailer,
# boot settings) lives in `config/environment.rb`. `snails new` fills in
# `app_name`; the file belongs to the app after that.
module Snails
  class Application
    def app_name
      "__APP_NAME__"
    end

    # Optional startup check. The framework never calls this method. If your
    # app wants the check, override it and call it from your own startup
    # path. The base implementation does nothing, so do not call `super`.
    #
    # def validate_settings!
    # end
  end
end
