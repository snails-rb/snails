# frozen_string_literal: true

# The app's collection policy: which finished spans and traces leave the
# tracer. Subclass it and override either predicate. The defaults keep every
# span and trace, so an app can implement only the decision it needs.
module Snails
  class Tracer
    class TracePolicy
      # whether to deliver this span. The default keeps it.
      #
      # @param span [Span] a finished span
      # @return [Boolean] true to keep the span
      def keep_span?(span)
        true
      end

      # whether to deliver the spans of this trace in the current batch. The
      # default keeps them. `trace.root` is nil when the batch holds only
      # children, so the policy decides with the spans it has.
      #
      # @param trace [Trace] the spans of one trace in the batch
      # @return [Boolean] true to keep the trace
      def keep_trace?(trace)
        true
      end
    end
  end
end
