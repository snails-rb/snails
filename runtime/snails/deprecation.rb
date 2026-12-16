# frozen_string_literal: true

# Deprecation notices for framework features that still work but will be
# removed in a named future version. One owner for the wording and the
# behavior, so a call site states only what is deprecated, when it goes,
# and what replaces it.
#
# The behavior follows the process mode by default — development logs,
# test writes to stderr, anything else (staging, production) is silent —
# and an app can set `Snails::Deprecation.behavior` in its environment
# configuration, e.g. to `:raise` in CI. Each feature is reported once
# per process, so a notice raised on a hot path cannot spam the log.
module Snails
  module Deprecation
    # Raised by `warn` when the behavior is `:raise`. An app that turns
    # deprecation notices into failures gets one error type to rescue or
    # to let fail its test run.
    class Error < StandardError
    end

    BEHAVIORS = [ :stderr, :log, :raise, :silence ]

    # the reporting behavior in effect: the app's setting, or the mode
    # default when nothing set one.
    #
    # @return [Symbol] one of `:stderr`, `:log`, `:raise`, `:silence`
    def self.behavior
      @behavior ||= default_behavior
    end

    # set the reporting behavior for every later notice in this process.
    #
    # @param value [Symbol] one of `:stderr`, `:log`, `:raise`, `:silence`
    # @raise [ArgumentError] `value` is not one of the four behaviors
    # @return [Symbol] the behavior now in effect
    def self.behavior=(value)
      if !BEHAVIORS.include?(value)
        raise ArgumentError, "deprecation behavior must be one of :stderr, :log, :raise, :silence"
      end
      @behavior = value
    end

    # report one deprecated feature, once per process. The first call
    # for a `feature` dispatches on the behavior; later calls are silent,
    # including after a `:raise` the caller rescued.
    #
    # @param feature [String] the deprecated surface, as the caller names it
    # @param removed_in [String] the version that removes it, e.g. "1.8.0"
    # @param replacement [String, nil] what to use instead, when there is one
    # @raise [Snails::Deprecation::Error] the behavior is `:raise`
    # @return [nil] always
    # @example
    #   Snails::Deprecation.warn("`resources` positional arguments",
    #     removed_in: "1.8.0", replacement: "`format:`/`only:` keywords")
    def self.warn(feature, removed_in:, replacement: nil)
      seen = (@seen ||= {})
      return nil unless seen[feature].nil?
      seen[feature] = true
      message = build_message(feature, removed_in, replacement)
      current = behavior
      if current == :stderr
        $stderr.puts(message)
      elsif current == :log
        Snails.logger.warn(message)
      elsif current == :raise
        raise Error, message
      end
      nil
    end

    # the one-line notice every behavior reports. The deprecation
    # timeline in the planning docs owns the removal versions; the
    # `removed_in` a call site passes is the literal it was given.
    def self.build_message(feature, removed_in, replacement)
      message = "[snails] " + feature + " is deprecated and will be removed in " + removed_in + "."
      if !replacement.nil?
        message = message + " Use " + replacement + " instead."
      end
      message
    end

    # the behavior a fresh process starts with, keyed on the mode
    # vocabulary: test output is watched, development has a log to
    # read, and a deployed process is not interrupted for a notice.
    def self.default_behavior
      if Snails.env.test?
        :stderr
      elsif Snails.env.development?
        :log
      else
        :silence
      end
    end

    private_class_method :build_message, :default_behavior
  end
end
