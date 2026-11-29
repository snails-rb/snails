# frozen_string_literal: true

# One timed interval inside a trace: the OTel span fields and the rules that
# keep a finished span stable. A span is created by `Tracer#start_span`, becomes
# current on its thread, and is removed when it finishes.
#
# The span name is low-cardinality; values belong in attributes. Attribute
# values are limited to the scalar types OTLP JSON supports.
#
# An app writes through `set_*`, `add_event`, `set_status`, and `finish`.
# Readers are for the tracer, encoder, and tests, not an app API.
module Snails
  class Tracer
    class Span
      # @api internal
      attr_reader :name, :trace_id, :span_id, :parent_span_id, :kind,
                  :start_time, :end_time, :status, :status_message

      # Build a span. The tracer calls this after the sampling decision; an
      # invalid field raises before the span enters the current-trace stack.
      #
      # @api internal
      # @param name [String] the low-cardinality span name
      # @param trace_id [String] the 32-hex trace id
      # @param span_id [String] the 16-hex span id
      # @param parent_span_id [String, nil] the parent span id, nil at a root
      # @param kind [Symbol] one of `Tracer::KINDS`
      # @param start_time [Time] the span's start
      # @param attributes [Hash{String => Object}] initial attributes
      # @param tracer [Tracer, nil] the tracer that buffers a finished span, nil
      #   for a span built directly by a test
      # @raise [ArgumentError] a field is missing, malformed, or unsupported
      # @return [void]
      def initialize(name:, trace_id:, span_id:, parent_span_id:, kind:, start_time:, attributes: {}, tracer: nil)
        validate_name(name)
        validate_trace_id(trace_id)
        validate_span_id(span_id)
        if !parent_span_id.nil?
          validate_span_id(parent_span_id)
        end
        validate_kind(kind)
        if !start_time.is_a?(Time)
          raise ArgumentError, "span start_time expects a Time"
        end
        if !attributes.is_a?(Hash)
          raise ArgumentError, "span attributes expect a Hash"
        end

        @name = name
        @trace_id = trace_id
        @span_id = span_id
        @parent_span_id = parent_span_id
        @kind = kind
        @start_time = start_time
        @end_time = nil
        @attributes = {}
        @events = []
        @links = []
        @status = :unset
        @status_message = nil
        @finished = false
        @tracer = tracer
        attributes.each { |key, value| set_attribute(key, value) }
      end

      # whether this span is still open and records its fields. A finished
      # span returns false, and a no-op span returns false for its entire
      # lifetime; every setter on either does nothing or raises.
      #
      # @api internal
      # @return [Boolean] true while the span retains the values it is given
      def recording?
        !@finished
      end

      # whether `finish` already ran.
      #
      # @api internal
      # @return [Boolean] true after the span closed
      def finished?
        @finished
      end

      # the span's attributes as a copy, so a reader cannot bypass the setter's
      # validation.
      #
      # @api internal
      # @return [Hash{String => Object}] the recorded attributes
      def attributes
        copy_attributes(@attributes)
      end

      # the span's links as copies, so a reader cannot change a finished span.
      #
      # @api internal
      # @return [Array<Hash{String => Object}>] the recorded links
      def links
        out = []
        @links.each do |link|
          out.push({
            "trace_id" => link["trace_id"],
            "span_id" => link["span_id"],
            "attributes" => copy_attributes(link["attributes"])
          })
        end
        out
      end

      # the span's events as copies, so a reader cannot change a finished span.
      #
      # @api internal
      # @return [Array<Hash{String => Object}>] the recorded events
      def events
        out = []
        @events.each do |event|
          out.push({
            "time" => event["time"],
            "name" => event["name"],
            "attributes" => copy_attributes(event["attributes"])
          })
        end
        out
      end

      # add a link to another span, for example the enqueue span that started
      # a job run in a new trace. An explicit link keeps that relationship
      # without making the new span part of the other trace.
      #
      # @param trace_id [String] the linked span's trace id
      # @param span_id [String] the linked span's span id
      # @param attributes [Hash{String => Object}] link attributes
      # @raise [ArgumentError] the span is finished, an id is malformed, or an
      #   attribute is unsupported
      # @return [void]
      def add_link(trace_id:, span_id:, attributes: {})
        ensure_open("link")
        validate_trace_id(trace_id)
        validate_span_id(span_id)
        if !attributes.is_a?(Hash)
          raise ArgumentError, "span link attributes expect a Hash"
        end

        copied = {}
        attributes.each do |key, value|
          validate_attribute_key(key)
          validate_attribute_value(key, value)
          copied[key] = value
        end
        @links.push({
          "trace_id" => trace_id,
          "span_id" => span_id,
          "attributes" => copied
        })
      end

      # change the name after a start-time guess, for example once a route
      # matches. The name is frozen at finish.
      #
      # @param name [String] the low-cardinality span name
      # @raise [ArgumentError] the span is finished or the name is invalid
      # @return [String] the assigned name
      def set_name(name)
        ensure_open("name")
        validate_name(name)
        @name = name
      end

      # add one attribute. The value types are the scalar types OTLP JSON
      # supports; an unsupported value raises rather than dropping the
      # attribute.
      #
      # @param key [String] the attribute name
      # @param value [String, Integer, Float, Boolean] the attribute value
      # @raise [ArgumentError] the span is finished, the key is invalid, or the
      #   value type is unsupported
      # @return [Object] the assigned value
      def set_attribute(key, value)
        ensure_open("attribute")
        validate_attribute_key(key)
        validate_attribute_value(key, value)
        @attributes[key] = value
      end

      # add one event with its own timestamp and attributes. An exception is
      # recorded as an event named `exception` with `exception.*` attributes.
      # An explicit timestamp lets a fixture pin the event time; nil means now.
      #
      # @param name [String] the event name
      # @param attributes [Hash{String => Object}] event attributes
      # @param timestamp [Time, nil] the event time; nil means now
      # @raise [ArgumentError] the span is finished or an event field is invalid
      # @return [void]
      def add_event(name, attributes: {}, timestamp: nil)
        ensure_open("event")
        validate_event_name(name)
        if !attributes.is_a?(Hash)
          raise ArgumentError, "span event attributes expect a Hash"
        end
        if !timestamp.nil? && !timestamp.is_a?(Time)
          raise ArgumentError, "span event timestamp expects a Time or nil"
        end

        copied = {}
        attributes.each do |key, value|
          validate_attribute_key(key)
          validate_attribute_value(key, value)
          copied[key] = value
        end
        time = timestamp.nil? ? Time.now.utc : timestamp
        @events.push({ "time" => time, "name" => name, "attributes" => copied })
      end

      # set the OTel status. A message is developer-facing and valid only with
      # `:error`; OTel ignores a description on `:ok` and `:unset`, so taking
      # one here would store a value OTLP drops.
      #
      # @param status [Symbol] one of `:unset`, `:ok`, `:error`
      # @param message [String, nil] the status message, only with `:error`
      # @raise [ArgumentError] the span is finished, a status field is invalid,
      #   or a message is given with `:ok` or `:unset`
      # @return [Symbol] the assigned status
      def set_status(status, message: nil)
        ensure_open("status")
        if status != :unset && status != :ok && status != :error
          raise ArgumentError, "span status must be :unset, :ok, or :error"
        end
        if !message.nil? && status != :error
          raise ArgumentError, "span status message is only valid with :error"
        end
        if !message.nil? && !message.is_a?(String)
          raise ArgumentError, "span status message expects a String or nil"
        end

        @status = status
        @status_message = message
        status
      end

      # record a failure as an `exception` event and set the span status to
      # `:error`. The event carries the type, message, and stacktrace when the
      # exception has one; the app re-raises the same failure.
      #
      # @param failure [Exception] the failure to record
      # @raise [ArgumentError] the span is finished or the value is not an Exception
      # @return [void]
      def record_exception(failure)
        ensure_open("exception")
        if !failure.is_a?(Exception)
          raise ArgumentError, "span record_exception expects an Exception, got " + failure.class.name
        end

        attributes = {
          "exception.type" => failure.class.name,
          "exception.message" => failure.message
        }
        frames = failure.backtrace
        if !frames.nil? && frames.length > 0
          attributes["exception.stacktrace"] = frames.join("\n")
        end
        add_event("exception", attributes: attributes)
        set_status(:error)
      end

      # close the span, make its parent current again, and hand it to the
      # tracer's buffer. An explicit end time lets a caller record a span with
      # fixed timestamps (the encoder fixture). A second call is a no-op, so an
      # `ensure` cannot close a span twice or move its end time.
      #
      # @param end_time [Time, nil] the end timestamp; nil means now
      # @raise [ArgumentError] end_time is neither a Time nor nil
      # @return [void]
      def finish(end_time: nil)
        return if @finished

        if !end_time.nil? && !end_time.is_a?(Time)
          raise ArgumentError, "span finish end_time expects a Time or nil"
        end

        @finished = true
        @end_time = end_time.nil? ? Time.now.utc : end_time
        Context.remove_span(self)
        @tracer.record_span(self) unless @tracer.nil?
      end

      # Reject any change after finish with one error message format.
      def ensure_open(what)
        if @finished
          raise ArgumentError, "span is finished; cannot change " + what
        end
      end

      def validate_name(value)
        validate_non_empty_string(value, "span name")
      end

      def validate_event_name(value)
        validate_non_empty_string(value, "span event name")
      end

      def validate_non_empty_string(value, label)
        if !value.is_a?(String) || value.empty?
          raise ArgumentError, label + " expects a non-empty String"
        end
      end

      def validate_trace_id(value)
        if !value.is_a?(String) || !Tracer::TRACE_ID_PATTERN.match?(value)
          raise ArgumentError, "span trace id expects 32 lowercase hex characters"
        end
        if value == Tracer::ZERO_TRACE_ID
          raise ArgumentError, "span trace id must not be all zero"
        end
      end

      def validate_span_id(value)
        if !value.is_a?(String) || !Tracer::SPAN_ID_PATTERN.match?(value)
          raise ArgumentError, "span id expects 16 lowercase hex characters"
        end
        if value == Tracer::ZERO_SPAN_ID
          raise ArgumentError, "span id must not be all zero"
        end
      end

      def validate_kind(value)
        if !Tracer::KINDS.include?(value)
          raise ArgumentError, "span kind must be one of " + Tracer::KINDS.join(", ")
        end
      end

      def validate_attribute_key(key)
        if !key.is_a?(String) || key.empty?
          raise ArgumentError, "span attribute key expects a non-empty String, got " + key.class.name
        end
      end

      def validate_attribute_value(key, value)
        if value.is_a?(String) || value.is_a?(Integer) || value.is_a?(Float) ||
           value == true || value == false
          return
        end
        raise ArgumentError, "span attribute " + key + " expects a String, Integer, Float, or Boolean, got " + value.class.name
      end

      def copy_attributes(source)
        out = {}
        source.each { |key, value| out[key] = value }
        out
      end

      private :ensure_open, :validate_name, :validate_event_name
      private :validate_non_empty_string, :validate_trace_id, :validate_span_id
      private :validate_kind, :validate_attribute_key, :validate_attribute_value
      private :copy_attributes
    end
  end
end
