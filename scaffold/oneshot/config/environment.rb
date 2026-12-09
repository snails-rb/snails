# App environment — the oneshot profile's wiring, run once at boot.
#
# Settings (values) are in `config/application.rb`. This file decides what to
# wire for the current mode: the process time zone and the logger settings.
# There is no job queue adapter and no mailer provider in this profile —
# the process runs one oneshot and exits; scheduling belongs to the caller
# (cron, a systemd timer, CI). The file belongs to the app. `snails sync`
# never rewrites it.
#
# Reopening `Snails::Main` here replaces the default entry behavior: boot
# requires this file last, so the last definition wins. The oneshot entry
# (`Snails::Main.start` in the core's oneshot slice) calls `oneshot_run` once
# with the process arguments; an `Integer` return value is the exit code,
# any other value means 0.

# Boot settings — read them at call time. Never capture one in a load-time
# constant.
#
# `SNAILS_ENV` (development|test|staging|production) is read on first use.
# The process zone: stored UTC instants are presented in this zone, and the
# app reads the zone back as `Snails.app.time_zone`. An unknown name raises
# here, so a typo fails at boot instead of leaving the process in UTC.
Snails.time_zone = "UTC"

# Logging — every call writes a local line to stderr by default. Without a
# level the mode decides: development writes debug, every other mode writes
# info and above. There is no level environment variable. Set the values
# here.
# Snails.logger.level            = :info
# Snails.logger.output           = $stdout
# Snails.logger.formatter        = MyFormatter.new
# Snails.logger.record_formatter = MyRecordFormatter.new
# Snails.logger.progname         = "myapp"

# The oneshot work — define the app's one-shot job here (or call a service
# under app/services/). Return the process exit code.
module Snails
  module Main
    def self.oneshot_run(args)
      # TODO: your one-shot work goes here.
      0
    end
  end
end
