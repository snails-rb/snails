require_relative "test_helper"
require_relative "harness_runner"

# Snails::Tracer::Propagation (core) — the W3C traceparent parser and
# formatter used by trace propagation.
class TracerPropagationTest < TestBase
  TRACE_ID = "0af7651916cd43dd8448eb211c80319c"
  PARENT_SPAN_ID = "b7ad6b7169203331"

  def assert_equal(expected, actual)
    raise("expected #{expected.inspect}, got #{actual.inspect}") unless expected == actual
  end

  def assert_argument_error(work)
    begin
      work.call
    rescue ArgumentError => e
      return e.message
    end
    raise("expected ArgumentError")
  end

  def assert_type_error(work)
    begin
      work.call
    rescue TypeError
      return
    end
    raise("expected TypeError")
  end

  # A valid traceparent yields the trace id, parent span id, and sampled bit.
  def test_parse_returns_the_trace_ids_and_sampled_flag
    sampled = Snails::Tracer::Propagation.parse_traceparent(
      "00-" + TRACE_ID + "-" + PARENT_SPAN_ID + "-01"
    )
    assert_equal TRACE_ID, sampled["trace_id"]
    assert_equal PARENT_SPAN_ID, sampled["parent_span_id"]
    assert_equal true, sampled["sampled"]

    unsampled = Snails::Tracer::Propagation.parse_traceparent(
      "00-" + TRACE_ID + "-" + PARENT_SPAN_ID + "-00"
    )
    assert_equal false, unsampled["sampled"]
  end

  # Missing or malformed headers are absent, not an error: the caller starts a
  # new trace.
  def test_parse_returns_nil_for_absent_or_malformed_headers
    assert_equal nil, Snails::Tracer::Propagation.parse_traceparent(nil)
    assert_equal nil, Snails::Tracer::Propagation.parse_traceparent("")
    assert_equal nil, Snails::Tracer::Propagation.parse_traceparent("01-" + TRACE_ID + "-" + PARENT_SPAN_ID + "-01")
    assert_equal nil, Snails::Tracer::Propagation.parse_traceparent("00-" + TRACE_ID + "-" + PARENT_SPAN_ID + "-01-extra")
    assert_equal nil, Snails::Tracer::Propagation.parse_traceparent("00-" + TRACE_ID.upcase + "-" + PARENT_SPAN_ID + "-01")
    assert_equal nil, Snails::Tracer::Propagation.parse_traceparent("00-00000000000000000000000000000000-" + PARENT_SPAN_ID + "-01")
    assert_equal nil, Snails::Tracer::Propagation.parse_traceparent("00-" + TRACE_ID + "-0000000000000000-01")
    assert_equal nil, Snails::Tracer::Propagation.parse_traceparent("00-" + TRACE_ID + "-" + PARENT_SPAN_ID + "-0g")

    assert_type_error(-> {
      Snails::Tracer::Propagation.parse_traceparent(42)
    })
  end

  # The formatter writes version 00, the ids, and the sampled flag; the result
  # parses back to the same values.
  def test_format_writes_a_traceparent_that_parses_back
    sampled = Snails::Tracer::Propagation.format_traceparent(
      trace_id: TRACE_ID,
      span_id: PARENT_SPAN_ID,
      sampled: true
    )
    assert_equal "00-" + TRACE_ID + "-" + PARENT_SPAN_ID + "-01", sampled
    assert_equal true, Snails::Tracer::Propagation.parse_traceparent(sampled)["sampled"]

    unsampled = Snails::Tracer::Propagation.format_traceparent(
      trace_id: TRACE_ID,
      span_id: PARENT_SPAN_ID,
      sampled: false
    )
    assert_equal "00-" + TRACE_ID + "-" + PARENT_SPAN_ID + "-00", unsampled
    assert_equal false, Snails::Tracer::Propagation.parse_traceparent(unsampled)["sampled"]
  end

  # The formatter rejects ids that would produce a malformed header.
  def test_format_rejects_invalid_ids
    message = assert_argument_error(-> {
      Snails::Tracer::Propagation.format_traceparent(
        trace_id: "00000000000000000000000000000000",
        span_id: PARENT_SPAN_ID,
        sampled: true
      )
    })
    assert_equal true, message.include?("all zero")

    message = assert_argument_error(-> {
      Snails::Tracer::Propagation.format_traceparent(
        trace_id: "not-hex",
        span_id: PARENT_SPAN_ID,
        sampled: true
      )
    })
    assert_equal true, message.include?("32 lowercase hex")

  end
end

FixtureRunner.run(TracerPropagationTest, [
  "test_parse_returns_the_trace_ids_and_sampled_flag",
  "test_parse_returns_nil_for_absent_or_malformed_headers",
  "test_format_writes_a_traceparent_that_parses_back",
  "test_format_rejects_invalid_ids"
])
