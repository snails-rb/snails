# frozen_string_literal: true

# The external half of tracing: buffer finished spans into batches, apply the
# optional trace policy, and hand the kept batch to the transport. A batch
# flushes at `MAX_SPANS` or once per `FLUSH_INTERVAL_SECONDS`; the HTTP call
# runs in `Snails::TraceDeliveryJob`, never on a request or job thread.
module Snails
  class Tracer
    class Delivery
      # The batch size that hands off without waiting for the clock.
      MAX_SPANS = 500

      # How often the scheduler flushes the buffer, in seconds.
      FLUSH_INTERVAL_SECONDS = 1

      # A batch the transport refused. It carries the span count so the local
      # failure line says how much was dropped, not just that something failed.
      class DroppedBatch < StandardError
        def initialize(count, cause)
          noun = count == 1 ? "span" : "spans"
          @count = count
          super("dropped " + count.to_s + " " + noun + ": " + cause.class.to_s + ": " + cause.message)
        end

        # how many spans were in the dropped batch.
        #
        # @return [Integer]
        def count
          @count
        end

        # how the local line reports the loss: spans are gone.
        #
        # @return [Symbol] `:error`
        def severity
          :error
        end
      end

      # A trace policy failure. The batch was still delivered, so no spans
      # were lost; the local line tells the operator the policy did not run.
      class PolicyWarning < StandardError
        def initialize(cause)
          super("trace policy failed; delivered the unfiltered batch: " + cause.class.to_s + ": " + cause.message)
        end

        # how the local line reports the failure: the batch was delivered.
        #
        # @return [Symbol] `:warn`
        def severity
          :warn
        end
      end

      def initialize
        @transport = nil
        @trace_policy = nil
        @trace_selector = nil
        @buffer = []
        @buffer_lock = Mutex.new
        @flush_registered = false
        @policy_warning_reported = false
      end

      # the object that receives finished span batches.
      #
      # @return [untyped] the current transport, nil when tracing is off
      def transport
        @transport
      end

      # replace the span destination. The contract is `deliver(spans)` with an
      # Array of `Span`; nil turns tracing off for spans started later. The
      # value is checked here so a typo fails where it is written, not in the
      # delivery path.
      #
      # @param value [untyped] an object that responds to `deliver`, or nil
      # @raise [ArgumentError] value is neither nil nor transport-like
      # @return [untyped] the assigned transport
      def transport=(value)
        if !value.nil? && !value.respond_to?(:deliver)
          raise ArgumentError, "Snails.tracer.transport expects an object that responds to deliver, got " + value.class.name
        end

        @transport = value
      end

      # the policy that chooses which finished spans and traces leave the
      # tracer, or nil when every span is delivered.
      #
      # @return [TracePolicy, nil] the current trace policy
      def trace_policy
        @trace_policy
      end

      # replace the trace policy. The policy implements `keep_span?(span)` and
      # `keep_trace?(trace)`; nil keeps every span. The value is checked here
      # so a typo fails at boot, not on the first batch.
      #
      # @param value [TracePolicy, nil] the collection policy
      # @raise [ArgumentError] value does not implement both predicates
      # @return [TracePolicy, nil] the assigned policy
      def trace_policy=(value)
        if !value.nil? && (!value.respond_to?(:keep_span?) || !value.respond_to?(:keep_trace?))
          raise ArgumentError, "Snails.tracer.trace_policy expects an object implementing keep_span? and keep_trace?, got " + value.class.name
        end

        @trace_policy = value
        @trace_selector = value.nil? ? nil : TraceSelector.new(value)
        @policy_warning_reported = false
        value
      end

      # make this process's buffer its own: spans buffered by the parent would
      # otherwise be sent by every child, and the inherited lock may be held by
      # a thread that does not exist here. The prefork servers call it as the
      # child's first statement, before the first span.
      #
      # @return [void]
      def after_fork
        @buffer_lock = Mutex.new
        @buffer = []
        @policy_warning_reported = false
        transport = @transport
        if !transport.nil? && transport.respond_to?(:after_fork)
          transport.after_fork
        end
      end

      # put the periodic flush callback on this process's scheduler.
      # `ActiveJob::Launcher.start` calls it once, before it spawns the loops,
      # so the registry is never written while the scheduler iterates it. The
      # flag makes a second call a no-op.
      #
      # @return [void]
      def register_flush
        return if @flush_registered

        @flush_registered = true
        ActiveJob::Scheduler.register_interval(FLUSH_INTERVAL_SECONDS, ->(_occurrence) { Snails.tracer.flush })
      end

      # append one finished span to the buffer and deliver the batch when it is
      # full. A non-fatal policy or transport failure is returned for the
      # tracer to report locally.
      #
      # @param span [Span] the finished span
      # @return [Exception, nil] the policy warning or dropped batch, or nil
      #   on success or with no transport configured
      def deliver(span)
        return nil if @transport.nil?

        batch = nil
        @buffer_lock.synchronize do
          @buffer << span
          if @buffer.length >= MAX_SPANS
            batch = @buffer
            @buffer = []
          end
        end
        return nil if batch.nil?

        deliver_batch(batch)
      end

      # deliver the current buffer now, even when it is not full. The periodic
      # scheduler calls it every `FLUSH_INTERVAL_SECONDS`; a shutting-down
      # process may call it once more. With no transport the buffer is dropped:
      # keeping the spans would let a transport configured later send old spans.
      #
      # @return [Exception, nil] the policy warning or dropped batch, or nil
      #   on success or with no transport configured
      def flush
        batch = nil
        @buffer_lock.synchronize do
          batch = @buffer
          @buffer = []
        end
        return nil if batch.length == 0
        return nil if @transport.nil?

        deliver_batch(batch)
      end

      # The one transport call both paths share. The trace policy runs once on
      # the finished batch; a raising or invalid policy fails open, so the
      # local warning is a return value and the original batch still leaves.
      # A transport failure is also a return value. Control and fatal
      # exceptions still propagate, matching the runtime's error boundary.
      def deliver_batch(spans)
        kept = spans
        policy_warning = nil
        if !@trace_selector.nil?
          begin
            kept = @trace_selector.select(spans)
            @policy_warning_reported = false
          rescue Exception => failure
            raise if Snails::ErrorBoundary.fatal?(failure)
            policy_warning = note_policy_warning(failure)
            kept = spans
          end
        end
        return policy_warning if kept.length == 0

        @transport.deliver(kept)
        policy_warning
      rescue Exception => failure
        raise if Snails::ErrorBoundary.fatal?(failure)
        DroppedBatch.new(kept.length, failure)
      end

      # One local line per run of working policies. A policy that fails on
      # every batch would otherwise write a line per flush; a successful
      # selection resets the flag.
      def note_policy_warning(failure)
        return nil if @policy_warning_reported

        @policy_warning_reported = true
        PolicyWarning.new(failure)
      end

      private :deliver_batch, :note_policy_warning
    end
  end
end
