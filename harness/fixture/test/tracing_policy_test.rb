require_relative "test_helper"
require_relative "harness_runner"

# The trace policy decides which finished spans and traces leave the tracer.
# It runs once on a batch: `keep_span?` drops individual spans, then
# `keep_trace?` drops the rest of a trace. A broken policy is reported locally
# and the original batch still leaves unfiltered.
class TracingPolicyTest < TestBase
  class SpanCapture
    def initialize
      @spans = []
    end

    def spans
      @spans
    end

    def deliver(spans)
      spans.each { |span| @spans.push(span) }
    end
  end

  class DropSpanPolicy < Snails::Tracer::TracePolicy
    def keep_span?(span)
      span.attributes["noise"] != true
    end
  end

  class DropTracePolicy < Snails::Tracer::TracePolicy
    def keep_trace?(trace)
      return true if trace.root.nil?

      trace.root.attributes["drop_root"] != true
    end
  end

  class RecordingPolicy < Snails::Tracer::TracePolicy
    def initialize
      @spans = []
      @traces = []
    end

    def spans
      @spans
    end

    def traces
      @traces
    end

    def keep_span?(span)
      @spans.push(span)
      true
    end

    def keep_trace?(trace)
      @traces.push(trace)
      true
    end
  end

  class RaisingPolicy < Snails::Tracer::TracePolicy
    def keep_span?(span)
      raise "policy down"
    end
  end

  class InvalidPolicy < Snails::Tracer::TracePolicy
    def keep_span?(span)
      :not_a_boolean
    end
  end

  def setup
    Snails.logger.transport = nil
    Snails.logger.output = CapturedLog.new
    Snails.logger.level = :info
    Snails::Tracer::Context.end_trace
    Snails.tracer.transport = nil
    Snails.tracer.flush
    Snails.tracer.sample_rate = 1.0
    Snails.tracer.trace_policy = nil
  end

  def assert_argument_error(work)
    begin
      work.call
    rescue ArgumentError => e
      return e.message
    end
    raise("expected ArgumentError")
  end

  def enable_capture
    capture = SpanCapture.new
    Snails.tracer.transport = capture
    capture
  end

  def start_root(name, attributes = {})
    Snails.tracer.start_span(name, kind: :server, attributes: attributes)
  end

  # No policy keeps the existing delivery contract.
  def test_without_a_policy_every_span_is_delivered
    capture = enable_capture
    Snails.tracer.in_span("app.work") { |span| span.set_attribute("app.key", "value") }
    Snails.tracer.flush
    assert_equal 1, capture.spans.length
  end

  # The policy must answer both predicates; nil restores the default.
  def test_trace_policy_setter_rejects_an_invalid_value
    message = assert_argument_error(-> { Snails.tracer.trace_policy = Object.new })
    assert_equal true, message.include?("keep_span?")
    assert_equal true, message.include?("keep_trace?")

    policy = DropSpanPolicy.new
    Snails.tracer.trace_policy = policy
    assert_equal policy, Snails.tracer.trace_policy
    Snails.tracer.trace_policy = nil
    assert_equal nil, Snails.tracer.trace_policy
  end

  # `keep_span?` drops one span and keeps the rest of the batch.
  def test_policy_drops_one_span_and_keeps_the_batch
    capture = enable_capture
    Snails.tracer.trace_policy = DropSpanPolicy.new
    Snails.tracer.in_span("keep.work") { |span| span.set_attribute("noise", false) }
    Snails.tracer.in_span("drop.work") { |span| span.set_attribute("noise", true) }
    Snails.tracer.flush
    assert_equal 1, capture.spans.length
    assert_equal "keep.work", capture.spans[0].name
  end

  # `keep_trace?` drops every span of a trace whose root is in the batch.
  def test_policy_drops_a_trace_whose_root_is_in_the_batch
    capture = enable_capture
    Snails.tracer.trace_policy = DropTracePolicy.new
    root = start_root("GET /traces", { "drop_root" => true })
    Snails.tracer.start_span("SELECT", kind: :client).finish
    root.finish
    Snails.tracer.flush
    assert_equal 0, capture.spans.length
  end

  # A root without the drop marker keeps the trace.
  def test_policy_keeps_a_normal_trace
    capture = enable_capture
    Snails.tracer.trace_policy = DropTracePolicy.new
    root = start_root("GET /widgets/:id")
    Snails.tracer.start_span("SELECT", kind: :client).finish
    root.finish
    Snails.tracer.flush
    assert_equal 2, capture.spans.length
  end

  # The policy sees only the current batch. A child delivered before its root
  # cannot be recalled when the root is dropped in a later batch.
  def test_policy_cannot_recall_a_child_delivered_before_its_root
    capture = enable_capture
    Snails.tracer.trace_policy = DropTracePolicy.new
    root = start_root("GET /traces", { "drop_root" => true })
    child = Snails.tracer.start_span("SELECT", kind: :client)
    child.finish
    Snails.tracer.flush
    root.finish
    Snails.tracer.flush
    assert_equal 1, capture.spans.length
    assert_equal "SELECT", capture.spans[0].name
  end

  # The policy receives a Trace object with the trace id, root, and spans.
  def test_policy_receives_the_trace_object
    capture = enable_capture
    policy = RecordingPolicy.new
    Snails.tracer.trace_policy = policy
    root = start_root("GET /widgets/:id")
    Snails.tracer.start_span("SELECT", kind: :client).finish
    root.finish
    Snails.tracer.flush

    assert_equal 1, policy.traces.length
    trace = policy.traces[0]
    assert_equal root.trace_id, trace.trace_id
    assert_equal root, trace.root
    assert_equal 2, trace.spans.length
    assert_equal 2, policy.spans.length
    assert_equal 2, capture.spans.length
  end

  # A batch with only children still produces a trace fragment whose root is
  # nil; the policy decides with the spans it has.
  def test_policy_sees_a_trace_without_a_root
    capture = enable_capture
    policy = RecordingPolicy.new
    Snails.tracer.trace_policy = policy
    root = start_root("GET /widgets/:id")
    child = Snails.tracer.start_span("SELECT", kind: :client)
    child.finish
    Snails.tracer.flush
    root.finish
    Snails.tracer.flush

    assert_equal 2, policy.traces.length
    assert_equal nil, policy.traces[0].root
    assert_equal 1, policy.traces[0].spans.length
    assert_equal 2, capture.spans.length
  end

  # A broken policy cannot break the app: the batch leaves unfiltered and the
  # tracer reports one local warning for a run of failures.
  def test_policy_failure_delivers_the_unfiltered_batch_once
    capture = enable_capture
    Snails.tracer.trace_policy = RaisingPolicy.new
    Snails.tracer.in_span("app.work") { |span| span.set_attribute("app.key", "value") }
    Snails.tracer.flush
    assert_equal 1, capture.spans.length
    messages = Snails.logger.output.messages
    assert_equal 1, messages.length
    assert_equal true, messages[0].include?("[tracer] trace policy failed; delivered the unfiltered batch: RuntimeError: policy down")

    Snails.tracer.in_span("app.work") { |span| }
    Snails.tracer.flush
    assert_equal 2, capture.spans.length
    assert_equal 1, Snails.logger.output.messages.length
  end

  # A predicate that returns something other than true or false is a policy
  # failure, not a silent decision.
  def test_policy_invalid_decision_delivers_the_unfiltered_batch
    capture = enable_capture
    Snails.tracer.trace_policy = InvalidPolicy.new
    Snails.tracer.in_span("app.work") { |span| }
    Snails.tracer.flush
    assert_equal 1, capture.spans.length
    text = Snails.logger.output.messages.join("\n")
    assert_equal true, text.include?("must return true or false")
  end

  # The base policy keeps every span and trace without app code.
  def test_base_policy_keeps_every_span
    capture = enable_capture
    Snails.tracer.trace_policy = Snails::Tracer::TracePolicy.new
    Snails.tracer.in_span("app.work") { |span| }
    Snails.tracer.flush
    assert_equal 1, capture.spans.length
  end

  # An unsampled trace creates no span, so the policy never runs.
  def test_policy_is_not_called_without_a_sampled_trace
    policy = RecordingPolicy.new
    Snails.tracer.trace_policy = policy
    Snails.tracer.sample_rate = 0.0
    Snails.tracer.in_span("app.work") { |span| }
    Snails.tracer.flush
    assert_equal 0, policy.spans.length
    assert_equal 0, policy.traces.length
  end
end

FixtureRunner.run(TracingPolicyTest, [
  "test_without_a_policy_every_span_is_delivered",
  "test_trace_policy_setter_rejects_an_invalid_value",
  "test_policy_drops_one_span_and_keeps_the_batch",
  "test_policy_drops_a_trace_whose_root_is_in_the_batch",
  "test_policy_keeps_a_normal_trace",
  "test_policy_cannot_recall_a_child_delivered_before_its_root",
  "test_policy_receives_the_trace_object",
  "test_policy_sees_a_trace_without_a_root",
  "test_policy_failure_delivers_the_unfiltered_batch_once",
  "test_policy_invalid_decision_delivers_the_unfiltered_batch",
  "test_base_policy_keeps_every_span",
  "test_policy_is_not_called_without_a_sampled_trace"
])
