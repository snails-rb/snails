# App environment — the environment-dependent wiring, run once at boot.
#
# Settings (values) are in config/application.rb; this file decides what to
# wire for the current mode: the logger settings, the job queue adapter, the
# mailer provider, and the boot settings below. It is app-owned — sync never
# rewrites it.
#
# Reopening `Snails::Main` here replaces the default entry behavior: boot
# requires this file last, so the last definition wins.
#
#   module Snails
#     module Main
#       def self.dispatch(req, res)
#         # ... the app's own pipeline
#       end
#     end
#   end

# Boot settings — read them at call time; never capture one into a load-time
# constant.
#
# SNAILS_ENV (development|test|staging|production) is read on first use.
# The process zone: stored UTC instants are presented in this zone, and the
# app reads the zone back as `Snails.app.time_zone`. An unknown name raises
# here, so a typo fails at boot instead of leaving the process in UTC.
Snails.time_zone = "UTC"

# Signing key — `Snails.app.secret_key_base` is the standard reader. Its
# source is the deployment's SECRET_KEY_BASE, and a missing value raises.
# If this app signs tokens and must fail before serving, read it from
# validate_settings! (config/application.rb) and call that from a place
# the app owns.

# Logging — every call writes a local line (stderr by default, tagged with
# the request id while a request runs) and, once a transport is set, a
# structured record that the job stack delivers to the destination in
# batches. Without a level the mode decides: development writes debug,
# every other mode writes info and above. There is no level env variable —
# set the slots here.
# Snails.logger.level            = :info
# Snails.logger.output           = $stdout
# Snails.logger.formatter        = MyFormatter.new
# Snails.logger.record_formatter = MyRecordFormatter.new
# Snails.logger.progname         = "myapp"
#
# Remote delivery stays off until a transport is set; the core ships an
# OTLP/HTTP one. Its endpoint is the receiver's base address — the transport
# appends the logs path itself. Endpoint and token are app-owned: declare
# them as readers in config/application.rb, then pass them here:
#
#   Snails.logger.host_name = "api-1"
#   Snails.logger.transport = Snails::Logger::OTLPTransport.new(
#     endpoint: Snails.app.otlp_endpoint!,
#     token: Snails.app.otlp_token!
#   )

# Job queue — in-process by default; any class with the adapter interface
# can be selected here (`snails-core/active_job/base.rb`).
ActiveJob.queue_adapter = ActiveJob::ProcessQueue

# Mail delivery — register a provider here, or CaptureMethod to collect
# without sending. A delivery with nothing registered raises.
# In test mode the test target captures deliveries into tmp/mail-capture.jsonl
# instead of sending.
# ActionMailer::Base.delivery_method = MyProvider
ActionMailer::Base.delivery_method = ActionMailer::DeliveryLog if Snails.env.test?
