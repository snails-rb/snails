# frozen_string_literal: true

# Apply a trace policy to one finished batch. The selector keeps the spans
# accepted by `keep_span?`, groups the kept spans by trace, then drops every
# span of a trace rejected by `keep_trace?`. A policy that returns anything
# other than true or false is an error; Delivery reports it locally and
# delivers the original batch.
module Snails
  class Tracer
    # @api internal
    class TraceSelector
      # @api internal
      # @param policy [TracePolicy] the app's collection policy
      # @return [void]
      def initialize(policy)
        @policy = policy
      end

      # @api internal
      # @param spans [Array<Span>] one finished batch
      # @return [Array<Span>] the spans to deliver
      def select(spans)
        kept = []
        spans.each do |span|
          kept.push(span) if keep_span?(span)
        end

        blocked = {}
        traces(kept).each do |trace|
          blocked[trace.trace_id] = true unless keep_trace?(trace)
        end
        kept.reject { |span| blocked[span.trace_id] }
      end

      private

      def keep_span?(span)
        decision = @policy.keep_span?(span)
        validate_decision(decision, "keep_span?")
        decision
      end

      def keep_trace?(trace)
        decision = @policy.keep_trace?(trace)
        validate_decision(decision, "keep_trace?")
        decision
      end

      def validate_decision(value, name)
        if value != true && value != false
          raise TypeError, "TracePolicy#" + name + " must return true or false, got " + value.class.name
        end
      end

      def traces(spans)
        groups = {}
        spans.each do |span|
          trace = groups[span.trace_id]
          if trace.nil?
            trace = Trace.new(span.trace_id)
            groups[span.trace_id] = trace
          end
          trace.add(span)
        end
        groups.values
      end
    end
  end
end
