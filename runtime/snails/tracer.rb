# frozen_string_literal: true

# The process-wide tracer: start spans, keep the current trace on this thread,
# and decide whether a new trace is recorded. Tracing stays off until a
# transport is set, so framework instrumentation can ask for a span on every
# request without paying for one when the app collects no traces.
#
# The app sets the transport, sample rate, and optional trace policy in
# config/environment.rb. `Delivery` buffers finished spans, applies the policy,
# and hands kept batches to the transport; the scheduler flushes once per
# interval and `TraceDeliveryJob` performs the HTTP call outside request and
# job threads.
require "securerandom"

module Snails
  # the process-wide tracer. It is memoized so every span reads the transport
  # and sample rate configured in config/environment.rb.
  #
  # @return [Tracer] the shared tracer
  def self.tracer
    @tracer ||= Tracer.new
  end

  # the runtime's one tracer. Apps call `in_span` around their own work and set
  # `transport` to turn collection on; the framework calls `start_span` from
  # instrumentation points where a block would cost more than a nil check.
  class Tracer
    # The span kinds OTel defines. The OTLP encoder maps each to its integer;
    # a span picks one when it starts and keeps it until finish.
    KINDS = [:internal, :server, :client, :producer, :consumer]

    # The ways a job run can relate to the span that enqueued it. `:link`
    # starts a new trace and links to the enqueue span; `:child` continues the
    # enqueue span's trace.
    JOB_TRACE_MODES = [:link, :child]

    private_constant :JOB_TRACE_MODES

    # The trace schema version the encoder writes into the resource. A field
    # rename or removal bumps it; an additive field does not.
    TRACE_SCHEMA_VERSION = 1

    # The W3C id rules: lowercase hex, fixed width, never all zero. A generated
    # id that comes out all zero is regenerated; a caller-supplied id is
    # rejected at the span and at the inbound context.
    TRACE_ID_PATTERN = /\A[0-9a-f]{32}\z/
    SPAN_ID_PATTERN = /\A[0-9a-f]{16}\z/
    ZERO_TRACE_ID = "00000000000000000000000000000000"
    ZERO_SPAN_ID = "0000000000000000"

    # The W3C sampled bit. Every span that exists is recorded, so the trace
    # fields written to the logger always include this flag.
    TRACE_FLAG_SAMPLED = 0x01

    def initialize
      @delivery = Delivery.new
      @sample_rate = nil
      @sampler = nil
      @db_query_text = false
      @job_trace_mode = nil
    end

    # the object that receives finished span batches, or nil when tracing is
    # off.
    #
    # @return [untyped] the current transport
    def transport
      @delivery.transport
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
      @delivery.transport = value
    end

    # the policy that chooses which finished spans and traces leave the
    # tracer, or nil when every span is delivered. The policy is not a
    # sampler; it decides after the spans exist.
    #
    # @return [TracePolicy, nil] the current trace policy
    def trace_policy
      @delivery.trace_policy
    end

    # replace the trace policy. The policy implements `keep_span?(span)` and
    # `keep_trace?(trace)`; nil keeps every span. The change applies to the
    # next batch. Validation and failure isolation live in the delivery layer.
    #
    # @param value [TracePolicy, nil] the collection policy
    # @raise [ArgumentError] value does not implement both predicates
    # @return [TracePolicy, nil] the assigned policy
    def trace_policy=(value)
      @delivery.trace_policy = value
    end

    # whether DB spans may carry the parameterized SQL as `db.query.text`.
    # Default false: the summary stays, the statement text does not. Raw
    # `exec` / `exec_query` text never qualifies even when this is true.
    #
    # @return [Boolean] true when parameterized SQL text is collected
    def db_query_text
      @db_query_text
    end

    # set whether DB spans collect parameterized SQL text. The change applies
    # to spans started later.
    #
    # @param value [Boolean] true to collect `db.query.text`
    # @raise [ArgumentError] value is not true or false
    # @return [Boolean] the assigned value
    def db_query_text=(value)
      if value != true && value != false
        raise ArgumentError, "Snails.tracer.db_query_text expects true or false"
      end

      @db_query_text = value
    end

    # how a job run connects to the enqueue span. `:link` (the default) starts
    # a new trace and links to the enqueue span, so a long wait or retry does
    # not extend the request trace. `:child` continues the enqueue span's
    # trace instead.
    #
    # @return [Symbol] `:link` or `:child`
    def job_trace_mode
      return :link if @job_trace_mode.nil?

      @job_trace_mode
    end

    # set how a job run connects to the enqueue span. The change applies to
    # job runs started later.
    #
    # @param value [Symbol] `:link` or `:child`
    # @raise [ArgumentError] value is not `:link` or `:child`
    # @return [Symbol] the assigned mode
    def job_trace_mode=(value)
      if !JOB_TRACE_MODES.include?(value)
        raise ArgumentError, "Snails.tracer.job_trace_mode expects :link or :child"
      end

      @job_trace_mode = value
    end

    # whether a transport is set. Framework instrumentation reads this before
    # starting span work; `start_span` returns nil either way.
    #
    # @return [Boolean] true when tracing is on
    def enabled?
      !transport.nil?
    end

    # the share of new traces to record. An unset rate follows the mode: every
    # trace in development and test, one in ten in staging and production. The
    # default applies when the app sets no rate; a set rate always wins.
    #
    # @return [Float] the sample rate between 0.0 and 1.0
    def sample_rate
      return @sample_rate unless @sample_rate.nil?

      Snails.env.development? || Snails.env.test? ? 1.0 : 0.1
    end

    # set the share of new traces to record. 0.0 is the kill switch: no new
    # trace starts even when a parent or an inbound `traceparent` asks for one.
    # A rate change applies to the next new trace; a running trace keeps
    # following its root's decision.
    #
    # @param value [Float, Integer] the sample rate between 0.0 and 1.0
    # @raise [ArgumentError] value is not a number between 0.0 and 1.0
    # @return [Float] the assigned rate
    def sample_rate=(value)
      rate = 0.0
      if value.is_a?(Integer)
        rate = value.to_f
      elsif value.is_a?(Float)
        rate = value
      else
        raise ArgumentError, "Snails.tracer.sample_rate expects a number, got " + value.class.name
      end
      if rate < 0.0 || rate > 1.0
        raise ArgumentError, "Snails.tracer.sample_rate must be between 0.0 and 1.0, got " + rate.to_s
      end

      @sample_rate = rate
      @sampler = Sampler.new(rate)
      rate
    end

    # run the block inside one span and return the block's value. When tracing
    # is off, or the new trace is not sampled, the block receives a no-op span
    # so the app does not branch on nil. A raised exception is recorded on the
    # span as an error status and an `exception` event, then raised again.
    #
    # @param name [String] the low-cardinality span name
    # @param attributes [Hash{String => Object}] initial span attributes
    # @param kind [Symbol] one of `KINDS`
    # @raise [ArgumentError] the block is missing
    # @raise [ArgumentError] a span argument is invalid
    # @return [Object] the block's return value
    # @example
    #   Snails.tracer.in_span("checkout.charge", attributes: { "order.id" => order.id }) do |span|
    #     span.set_attribute("payment.provider", "stripe")
    #   end
    def in_span(name, attributes: {}, kind: :internal)
      if !block_given?
        raise ArgumentError, "Snails.tracer.in_span requires a block"
      end

      # An app span started with no request or job around it owns the trace
      # scope. A sampled root leaves no stored context, but an unsampled root
      # stores one for propagation, so the block must clear it on the way out.
      root = enabled? && Context.current_span.nil? && Context.trace_id.nil?
      span = start_span(name, attributes: attributes, kind: kind)
      if span.nil?
        span = NoopSpan.new(name)
        value = nil
        begin
          value = yield span
        ensure
          span.finish
          Context.end_trace if root
        end
        return value
      end

      begin
        yield span
      rescue Exception => failure
        span.record_exception(failure) unless span.finished?
        raise
      ensure
        span.finish
      end
    end

    # start a span and make it the current span on this thread. The span
    # becomes a child of the current span when one is active; otherwise it
    # continues an inbound trace set by `Context.begin_trace`, or starts a new
    # trace sampled at `sample_rate`. Tracing off returns nil. A trace that is
    # not sampled returns nil and creates no span, but an unsampled root keeps
    # a local span id so outbound calls can still propagate the trace id.
    #
    # @param name [String] the low-cardinality span name
    # @param attributes [Hash{String => Object}] initial span attributes
    # @param kind [Symbol] one of `KINDS`
    # @return [Span, nil] the started span, or nil when nothing is recorded
    # @raise [ArgumentError] a span argument is invalid, once a span is created
    def start_span(name, attributes: {}, kind: :internal)
      return nil unless enabled?

      parent = Context.current_span
      trace_id = Context.trace_id
      parent_span_id = Context.parent_span_id
      parent_sampled = nil
      if !parent.nil?
        trace_id = parent.trace_id
        parent_span_id = parent.span_id
        parent_sampled = true
      elsif trace_id.nil?
        trace_id = new_trace_id
        parent_span_id = nil
      else
        parent_sampled = Context.sampled?
      end

      sampled = sampler.sample?(trace_id, parent_sampled)
      if !sampled
        # A root that is not sampled still owns this trace decision, so a
        # nested span cannot start a fresh trace and escape the sampling.
        # The stack is empty at a root, so replacing it is safe. The local
        # span id lets an outbound header carry a valid parent id even though
        # this span is not exported.
        if parent.nil? && Context.local_span_id.nil?
          Context.begin_trace(trace_id, parent_span_id, false, Context.tracestate)
          Context.set_local_span_id(new_span_id)
        end
        return nil
      end

      span = Span.new(
        name: name,
        trace_id: trace_id,
        span_id: new_span_id,
        parent_span_id: parent_span_id,
        kind: kind,
        start_time: Time.now.utc,
        attributes: attributes,
        tracer: self
      )
      Context.push_span(span)
      span
    end

    # The process-wide resource attributes for one span batch: the shared
    # values plus the trace schema version.
    #
    # @api internal
    # @return [Hash{String => Object}] the resource attributes
    def resource_attributes
      fields = Snails::OTLP::Resource.attributes
      fields["snails.trace.schema_version"] = TRACE_SCHEMA_VERSION
      fields
    end

    # the span this thread is inside, or nil outside one.
    #
    # @return [Span, nil] the current span
    def current_span
      Context.current_span
    end

    # the current trace id: the current span's id, or the id kept for an
    # unsampled root. nil when no trace is active.
    #
    # @return [String, nil] the 32-hex trace id
    def trace_id
      span = current_span
      return span.trace_id unless span.nil?
      return nil if Context.local_span_id.nil?

      Context.trace_id
    end

    # the W3C `traceparent` value for the current trace, or nil when no trace
    # is active. It is built from the current span, or from the local span id
    # kept for an unsampled root, so a sampled-out trace still propagates.
    #
    # @return [String, nil] `00-<trace-id>-<span-id>-<flags>`
    def traceparent
      span = current_span
      if !span.nil?
        return Propagation.format_traceparent(
          trace_id: span.trace_id,
          span_id: span.span_id,
          sampled: span.recording?
        )
      end

      trace_id = Context.trace_id
      span_id = Context.local_span_id
      return nil if trace_id.nil? || span_id.nil?

      Propagation.format_traceparent(trace_id: trace_id, span_id: span_id, sampled: false)
    end

    # The W3C trace headers for the current trace: `traceparent` and, when
    # the inbound trace carried one, `tracestate`. An app merges them into an
    # outbound request inside the client span, so the downstream server span
    # is that client span's child. Tracing off or no trace returns an empty
    # Hash, so a merge is always safe. A trace that is not recorded still
    # yields `traceparent` with `sampled=0`, so the downstream keeps the trace
    # id.
    #
    # @return [Hash{String => String}] the trace propagation headers
    # @example
    #   headers.merge!(Snails.tracer.trace_headers)
    def trace_headers
      value = traceparent
      return {} if value.nil?

      headers = { "traceparent" => value }
      state = Context.tracestate
      if !state.nil? && !state.empty?
        headers["tracestate"] = state
      end
      headers
    end

    # The sampler for the current rate. A rate set in config/environment.rb
    # creates it; an unset rate follows the mode until the mode or the rate
    # changes.
    def sampler
      rate = sample_rate
      if @sampler.nil? || @sampler.sample_rate != rate
        @sampler = Sampler.new(rate)
      end
      @sampler
    end

    # Buffer one finished span for the next flush. The transport controls
    # delivery, so a span that finishes while none is set is dropped.
    #
    # @api internal
    # @param span [Span] the finished span
    # @return [void]
    def record_span(span)
      report_outcome(@delivery.deliver(span))
    end

    # hand the buffered spans to the transport as one batch. The periodic
    # scheduler calls it every `Delivery::FLUSH_INTERVAL_SECONDS`; a
    # shutting-down process may call it once more.
    #
    # @return [void]
    def flush
      report_outcome(@delivery.flush)
    end

    # put the periodic span flush on this process's scheduler. Called once by
    # `ActiveJob::Launcher.start`; a second call is a no-op.
    #
    # @return [void]
    def register_flush
      @delivery.register_flush
    end

    # make this process's span buffer its own after a fork: drop the parent's
    # buffer and lock and let the transport discard its socket.
    #
    # @return [void]
    def after_fork
      @delivery.after_fork
    end

    # A fresh W3C trace id: 32 lowercase hex characters, never all zero.
    def new_trace_id
      id = SecureRandom.hex(16)
      while id == ZERO_TRACE_ID
        id = SecureRandom.hex(16)
      end
      id
    end

    # A fresh W3C span id: 16 lowercase hex characters, never all zero.
    def new_span_id
      id = SecureRandom.hex(8)
      while id == ZERO_SPAN_ID
        id = SecureRandom.hex(8)
      end
      id
    end

    # One local line for a delivery outcome, and nothing for nil. The line is
    # written here rather than inside Delivery because it must not go back
    # through the transport; a failing transport would otherwise log through
    # itself.
    def report_outcome(outcome)
      Snails.logger.report_local(outcome.severity, "[tracer] " + outcome.message) unless outcome.nil?
    end

    private :sampler, :report_outcome, :new_trace_id, :new_span_id
  end
end
