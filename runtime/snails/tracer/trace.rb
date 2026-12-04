# frozen_string_literal: true

# The spans of one trace in one delivery batch. A trace can be split across
# batches, so `root` may be nil; the policy decides with the spans it has.
module Snails
  class Tracer
    class Trace
      # @return [String] the 32-hex trace id shared by these spans
      attr_reader :trace_id

      # @api internal
      # @param trace_id [String] the 32-hex trace id shared by the spans
      # @return [void]
      def initialize(trace_id)
        @trace_id = trace_id
        @spans = []
        @root = nil
      end

      # the root span in this batch, or nil when the batch holds only children.
      #
      # @return [Span, nil] the parentless span
      def root
        @root
      end

      # the spans in this batch as a copy, so a policy cannot change the batch.
      #
      # @return [Array<Span>] the recorded spans
      def spans
        @spans.dup
      end

      # yield each span in the batch.
      #
      # @yieldparam span [Span] one recorded span
      # @return [void]
      def each_span
        @spans.each { |span| yield span }
        nil
      end

      # @api internal
      # Add one span to this trace. The first parentless span becomes the root.
      #
      # @param span [Span] a finished span
      # @return [void]
      def add(span)
        @spans.push(span)
        if @root.nil? && span.parent_span_id.nil?
          @root = span
        end
        nil
      end
    end
  end
end
