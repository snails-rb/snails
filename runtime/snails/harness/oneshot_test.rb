module Snails
  module Harness
    # The outcome of one oneshot binary run — what a oneshot case asserts on.
    # `exit_status` is always an Integer: a process that ends by signal has
    # no exit status (`Process::Status#exitstatus` is nil), and that reads
    # back as -1 here so a plain `assert_equal(0, result.exit_status)` fails
    # instead of comparing against nil.
    class OneshotResult
      attr_reader :exit_status, :stdout, :stderr

      def initialize(exit_status, stdout, stderr)
        @exit_status = exit_status.nil? ? -1 : exit_status
        @stdout = stdout
        @stderr = stderr
      end

      # true when the oneshot process exited 0.
      #
      # @return [Boolean] whether the exit status is 0
      def success?
        @exit_status == 0
      end
    end

    # Base class for oneshot cases — a oneshot app's test classes inherit it,
    # e.g. `class ProducerSmokeTest < Snails::Harness::OneshotTest`. The oneshot
    # binary is a subprocess, not the live server: `run_oneshot` runs it and
    # hands back a `OneshotResult`. Assertions are the shared ones from
    # `IntegrationTest`.
    #
    # The binary's environment is the inherited test-process environment,
    # overridden by the oneshot env file (`ONESHOT_ENV_FILE`, set by the harness
    # engine to test/support/test.env), with `SNAILS_ENV=test` as the
    # default when neither sets it. Per-run overrides go through `env:`.
    # A receiver the oneshot pushes to is the app's own test support code —
    # the harness provides the run, not the other end of it.
    class OneshotTest < IntegrationTest
      # Run the built oneshot binary once and capture its outcome.
      #
      # The binary path comes from `ONESHOT_BIN` (the harness oneshot mode
      # builds the app binary and sets it); without it the case fails
      # loudly instead of silently testing nothing.
      #
      # @param args [Array<String>] the process arguments after the program name
      # @param env [Hash] per-run environment overrides (values are stringified)
      # @return [OneshotResult] the captured exit status, stdout, and stderr
      # @raise [RuntimeError] when `ONESHOT_BIN` is not set
      # @example
      #   result = run_oneshot(env: { "TELEMETRY_URL" => receiver_url })
      #   assert_equal(0, result.exit_status)
      def run_oneshot(args = [], env: {})
        binary = ENV["ONESHOT_BIN"]
        if binary.nil? || binary.empty?
          raise "ONESHOT_BIN is not set — run the cases through the harness oneshot mode (bin/test)"
        end

        merged = {}
        ENV.each_pair { |k, v| merged[k] = v }
        load_oneshot_env_file(merged)
        merged["SNAILS_ENV"] = "test" unless merged.key?("SNAILS_ENV")
        env.each_pair { |k, v| merged[k] = v.to_s }

        stdout, stderr, status = Open3.capture3(merged, binary, *args)
        OneshotResult.new(status.exitstatus, stdout, stderr)
      end

      private

      # Merge the oneshot env file (`KEY=value` lines) into the subprocess
      # environment. A missing path or file leaves the environment as the
      # inherited test-process values.
      def load_oneshot_env_file(merged)
        path = ENV["ONESHOT_ENV_FILE"]
        return if path.nil? || path.empty? || !File.exist?(path)

        File.readlines(path).each do |line|
          line = line.strip
          next if line.empty? || line.start_with?("#")

          key, value = line.split("=", 2)
          next if key.nil? || value.nil?

          merged[key.strip] = value.strip
        end
      end
    end
  end
end
