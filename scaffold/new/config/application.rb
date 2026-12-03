# App settings — one reader per setting, read through `Snails.app.<name>`.
#
# The name states the contract:
#   name             optional or defaulted; nil means "not configured"
#   name!            required; raises when missing
#   name?            boolean feature flag
#   name_configured? an optional pair is present as a whole
#
# Read ENV here, convert to the type the app uses, and keep the default in
# the method. App code reads `Snails.app` for its settings, never `ENV`.
# Environment-dependent wiring (time zone, queue adapter, mailer, boot
# settings) lives in
# config/environment.rb. Project template: `snails new` fills in app_name;
# app-owned afterwards.
module Snails
  class Application
    def app_name
      "__APP_NAME__"
    end

    # Optional startup check. The framework never calls this method; an app
    # that wants the check overrides it and calls it from a place the app
    # owns. The base implementation does nothing, so an override replaces it
    # without `super`.
    #
    # def validate_settings!
    # end
  end
end
