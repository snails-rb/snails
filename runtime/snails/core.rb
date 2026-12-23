# The profile-shared head of the `Snails` global: the modules every boot
# profile loads, in the order the `all` profile has always loaded them.
#
# `runtime/snails.rb` (the `all` entry index) requires this file first and
# then the queue/routing/entry tail. The `oneshot` profile requires this file
# alone, so a one-shot binary never loads the tail's web slices.
#
# `logger` loads before the files that reopen it, and `application` loads
# before the app's config/application.rb reopen.
require_relative "utils"
require_relative "root_path"
require_relative "security"
require_relative "message_verifier"
require_relative "error_boundary"
require_relative "env"
require_relative "cache"
require_relative "cron"
require_relative "otlp"
require_relative "logger"
require_relative "logger/formatter"
require_relative "logger/record"
require_relative "logger/record_formatter"
require_relative "logger/batch"
require_relative "logger/delivery"
require_relative "logger/context"
require_relative "logger/log_delivery_job"
require_relative "logger/otlp_transport"
require_relative "tracer"
require_relative "tracer/trace"
require_relative "tracer/trace_policy"
require_relative "tracer/trace_selector"
require_relative "tracer/propagation"
require_relative "tracer/delivery"
require_relative "tracer/sampler"
require_relative "tracer/span"
require_relative "tracer/noop_span"
require_relative "tracer/context"
require_relative "tracer/otlp_encoder"
require_relative "tracer/otlp_transport"
require_relative "tracer/trace_delivery_job"
require_relative "metrics"
require_relative "metrics/otlp_transport"
require_relative "observability"
require_relative "version"
require_relative "deprecation"
require_relative "application"
require_relative "cors"

require_relative "form/attributes"
require_relative "form/type_check"
require_relative "form/rule_options"
require_relative "form/rule_engine"
require_relative "form/errors"
require_relative "form"
