# App environment — the environment-dependent wiring, run once at boot.
#
# Settings (values) are in `config/application.rb`. This file decides what to
# wire for the current mode: the logger settings, the job queue adapter, the
# mailer provider, and the boot settings below. The file belongs to the app.
# `snails sync` never rewrites it.
#
# Reopening `Snails::Main` here replaces the server entry's default behavior:
# boot requires this file last, so the last definition wins. A worker target
# added with `snails generate worker` reads `Snails::Main::Worker`; reopen that
# module for worker-specific behavior.
#
#   module Snails
#     module Main
#       def self.dispatch(req, res)
#         # ... the app's own pipeline
#       end
#     end
#   end

# Boot settings — read them at call time. Never capture one in a load-time
# constant.
#
# `SNAILS_ENV` (development|test|staging|production) is read on first use.
# The process zone: stored UTC instants are presented in this zone, and the
# app reads the zone back as `Snails.app.time_zone`. An unknown name raises
# here, so a typo fails at boot instead of leaving the process in UTC.
Snails.time_zone = "UTC"

# Signing key — `Snails.app.secret_key_base` is the standard reader. It reads
# `SECRET_KEY_BASE` from the deployment and raises when the value is missing.
# If your app signs tokens and must fail before serving, call it from
# `validate_settings!` in `config/application.rb`, then call that method from
# your own startup path.

# Logging — every call writes a local line to stderr by default, tagged with
# the request id while a request runs. Once a transport is set, the logger
# also writes a structured record that jobs deliver to the destination in
# batches. Without a level the mode decides: development writes debug, every
# other mode writes info and above. There is no level environment variable.
# Set the values here.
# Snails.logger.level            = :info
# Snails.logger.output           = $stdout
# Snails.logger.formatter        = MyFormatter.new
# Snails.logger.record_formatter = MyRecordFormatter.new
# Snails.logger.progname         = "myapp"
#
# Remote delivery stays off until observability is configured. The standard
# declaration wires the OTLP log, trace, and worker metrics transports to one
# receiver and announces the app's protocol capabilities. The framework's own
# events and worker loop metrics are announced automatically; `capabilities:`
# adds app-specific domain events.
# The endpoint is the receiver's base address; each transport appends its own
# OTLP path. Declare the endpoint and token as readers in
# `config/application.rb`, then pass them here:
#
#   Snails::Observability.configure(
#     endpoint: Snails.app.otlp_endpoint!,
#     token: Snails.app.otlp_token!,
#     host_name: "api-1",
#     capabilities: %w[posts.published]
#   )

# Job queue — in-process by default. Any class with the adapter interface can
# be selected here (`snails-core/active_job/base.rb`).
ActiveJob.queue_adapter = ActiveJob::ProcessQueue

# Mail delivery — register a provider here (a class implementing
# `deliver(message)` and returning an `ActionMailer::DeliveryResult`), or
# CaptureMethod to collect without sending. A delivery with nothing registered
# raises. In test mode, deliveries are captured into `tmp/mail-capture.jsonl`
# instead of sent.
# ActionMailer::Base.delivery_method = MyProvider
ActionMailer::Base.delivery_method = ActionMailer::DeliveryLog if Snails.env.test?
