# Batch process entry — run the app's one-shot work once and exit.
#
# Loaded by `runtime/boot/batch.rb` instead of the server entry
# (`main/server.rb` + `main/dispatch.rb`). There is no database to configure,
# no lease to require, and no loop to register: the caller (cron, a systemd
# timer, CI) owns the schedule, and this process owns one run.
#
# The app defines the work by reopening this module in
# `config/environment.rb` (the boot chain's last require, so the reopen
# wins):
#
#   module Snails
#     module Main
#       def self.batch_run(args)
#         # ... one-shot work ...
#         0
#       end
#     end
#   end
module Snails
  module Main
    # Run the batch once and exit with its status.
    #
    # `--help`/`-h` as the only argument prints usage and exits 0. Any other
    # arguments go to `batch_run` untouched. An `Integer` return value is the
    # exit code; any other value means 0. A failure prints one line to stderr
    # and exits 1, except process-stopping failures (see
    # `Snails::ErrorBoundary.fatal?`), which escape.
    #
    # @return [void]
    def self.start
      if ARGV.length == 1 && (ARGV[0] == "--help" || ARGV[0] == "-h")
        puts "usage: " + $PROGRAM_NAME + " [args...]"
        puts ""
        puts "  -h, --help   show this help and exit"
        puts ""
        puts "Arguments are passed to Snails::Main.batch_run (app-defined)."
        exit(0)
      end

      begin
        result = batch_run(ARGV)
      rescue Exception => failure
        raise if Snails::ErrorBoundary.fatal?(failure)

        $stderr.puts("[" + Snails.app.app_name + "] batch failed: " + failure.class.to_s + ": " + failure.message.to_s.lines.first.to_s)
        exit(1)
      end
      exit(result.is_a?(Integer) ? result : 0)
    end

    # The app's one-shot work. The core default raises so a batch binary
    # without an app definition fails loudly instead of exiting 0 having
    # done nothing.
    #
    # @param args [Array<String>] the process arguments after the program name
    # @return [Integer] the process exit code (any other value means 0)
    def self.batch_run(args)
      raise NotImplementedError, "define Snails::Main.batch_run in config/environment.rb"
    end
  end
end
