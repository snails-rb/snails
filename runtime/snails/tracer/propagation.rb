# frozen_string_literal: true

# The W3C `traceparent` header format. The HTTP boundary reads inbound headers
# through it, and outbound headers and queued job context can share the same
# rules instead of keeping separate parsers.
#
# `tracestate` stays opaque and belongs to the caller; this module owns only
# the header that carries the trace id, parent span id, and sampled flag.
module Snails
  class Tracer
    module Propagation
      # Parse a W3C `traceparent` value. A missing, empty, malformed, or
      # unsupported-version header returns nil so the caller can start a new
      # trace. A nil header and an empty string are both "not provided".
      #
      # @param header [String, nil] the header value
      # @return [Hash{String => Object}, nil] the trace id, parent span id, and
      #   sampled flag, or nil when the header is absent or invalid
      # @raise [ArgumentError] header is neither a String nor nil
      def self.parse_traceparent(header)
        return nil if header.nil?
        if !header.is_a?(String)
          raise ArgumentError, "traceparent expects a String or nil, got " + header.class.name
        end
        return nil if header.empty?

        parts = header.split("-")
        return nil if parts.length != 4 || parts[0] != "00"
        trace_id = parts[1]
        parent_span_id = parts[2]
        flags = parts[3]
        if !Tracer::TRACE_ID_PATTERN.match?(trace_id) || trace_id == Tracer::ZERO_TRACE_ID
          return nil
        end
        if !Tracer::SPAN_ID_PATTERN.match?(parent_span_id) || parent_span_id == Tracer::ZERO_SPAN_ID
          return nil
        end
        return nil if !flags.match?(/\A[0-9a-fA-F]{2}\z/)

        {
          "trace_id" => trace_id,
          "parent_span_id" => parent_span_id,
          "sampled" => "13579bdf".include?(flags[1, 1].to_s.downcase)
        }
      end

      # Format a W3C `traceparent` value from a span's ids and sampling
      # decision. The span id is written into the header's parent-id field.
      #
      # @param trace_id [String] the 32-hex trace id
      # @param span_id [String] the 16-hex span id
      # @param sampled [Boolean] true when the trace is recorded
      # @raise [ArgumentError] an id is malformed or sampled is not a Boolean
      # @return [String] the `00-<trace-id>-<span-id>-<flags>` header
      def self.format_traceparent(trace_id:, span_id:, sampled:)
        validate_trace_id(trace_id)
        validate_span_id(span_id)
        if sampled != true && sampled != false
          raise ArgumentError, "traceparent sampled flag expects true or false"
        end

        "00-" + trace_id + "-" + span_id + (sampled ? "-01" : "-00")
      end

      def self.validate_trace_id(value)
        if !value.is_a?(String) || !Tracer::TRACE_ID_PATTERN.match?(value)
          raise ArgumentError, "traceparent trace id expects 32 lowercase hex characters"
        end
        if value == Tracer::ZERO_TRACE_ID
          raise ArgumentError, "traceparent trace id must not be all zero"
        end
      end

      def self.validate_span_id(value)
        if !value.is_a?(String) || !Tracer::SPAN_ID_PATTERN.match?(value)
          raise ArgumentError, "traceparent span id expects 16 lowercase hex characters"
        end
        if value == Tracer::ZERO_SPAN_ID
          raise ArgumentError, "traceparent span id must not be all zero"
        end
      end

      private_class_method :validate_trace_id, :validate_span_id
    end
  end
end
