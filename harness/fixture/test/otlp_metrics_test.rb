require_relative "test_helper"
require_relative "harness_runner"

# Snails::OTLP::Metrics (core) — the pure OTLP metrics body builder. Cases
# cover gauge and sum entries, number/time/attribute encoding, the
# resourceMetrics wrapper, and entry validation.
class OtlpMetricsTest < TestBase
  def rejected
    begin
      yield
    rescue ArgumentError
      return true
    end
    false
  end

  # A gauge entry carries name, unit, description, and data points; a point
  # encodes Float as asDouble, Integer as an asInt string, and string, integer,
  # double, boolean attributes as OTLP AnyValues. Nil attributes are omitted.
  def test_gauge_entry_and_point_encoding
    time = Time.utc(2026, 12, 24, 0, 0, 0)
    point = Snails::OTLP::Metrics.point(0.5, time, {
      "snails.role" => "worker", "snails.loop.index" => 0, "ratio" => 0.25, "live" => true, "skip" => nil
    })
    assert_equal (time.to_i * 1000000000).to_s, point["timeUnixNano"]
    assert_equal 0.5, point["asDouble"]
    attrs = point["attributes"]
    assert_equal 4, attrs.length
    assert_equal({ "key" => "snails.role", "value" => { "stringValue" => "worker" } }, attrs[0])
    assert_equal({ "key" => "snails.loop.index", "value" => { "intValue" => "0" } }, attrs[1])
    assert_equal({ "key" => "ratio", "value" => { "doubleValue" => 0.25 } }, attrs[2])
    assert_equal({ "key" => "live", "value" => { "boolValue" => true } }, attrs[3])

    entry = Snails::OTLP::Metrics.gauge_entry("snails.job.loop.busy", "1", "1 while busy.", [ point ])
    assert_equal "snails.job.loop.busy", entry["name"]
    assert_equal "1", entry["unit"]
    assert_equal "1 while busy.", entry["description"]
    assert_equal 1, entry["gauge"]["dataPoints"].length
    assert_equal point, entry["gauge"]["dataPoints"][0]
  end

  # A sum entry encodes its explicit temporality and monotonic flag; a nil
  # description is omitted and an integer point encodes as an asInt string.
  def test_sum_entry_encodes_temporality_and_monotonic
    point = Snails::OTLP::Metrics.point(42, "1700000000000000000")
    cumulative = Snails::OTLP::Metrics.sum_entry("requests", "1", nil, [ point ], temporality: :cumulative, monotonic: true)
    assert_equal nil, cumulative["description"]
    assert_equal 2, cumulative["sum"]["aggregationTemporality"]
    assert_equal true, cumulative["sum"]["isMonotonic"]
    assert_equal "42", cumulative["sum"]["dataPoints"][0]["asInt"]
    delta = Snails::OTLP::Metrics.sum_entry("active", "1", "Active items.", [ point ], temporality: :delta, monotonic: false)
    assert_equal 1, delta["sum"]["aggregationTemporality"]
    assert_equal false, delta["sum"]["isMonotonic"]
    assert_equal "Active items.", delta["description"]
  end

  # The body wraps resource attributes and caller-built scopeMetrics in the
  # OTLP resourceMetrics envelope; resource attributes use AnyValue encoding
  # and omit nil values.
  def test_body_wraps_resource_and_scope_metrics
    point = Snails::OTLP::Metrics.point(1, 1700000000000000000)
    entry = Snails::OTLP::Metrics.gauge_entry("snails.job.loop.alive", "1", "1 while alive.", [ point ])
    scope = [ { "scope" => { "name" => "test.metrics", "version" => "1" }, "metrics" => [ entry ] } ]
    body = Snails::OTLP::Metrics.body({
      "service.name" => "api", "process.pid" => 12, "ratio" => 0.5, "ok" => true, "skip" => nil
    }, scope)
    resource = body["resourceMetrics"][0]["resource"]
    attrs = resource["attributes"]
    assert_equal 4, attrs.length
    assert_equal({ "key" => "service.name", "value" => { "stringValue" => "api" } }, attrs[0])
    assert_equal({ "key" => "process.pid", "value" => { "intValue" => "12" } }, attrs[1])
    assert_equal({ "key" => "ratio", "value" => { "doubleValue" => 0.5 } }, attrs[2])
    assert_equal({ "key" => "ok", "value" => { "boolValue" => true } }, attrs[3])
    assert_equal scope, body["resourceMetrics"][0]["scopeMetrics"]
  end

  # A point accepts a Time with microseconds, or a decimal nanosecond string
  # or integer; nil attributes leave the attributes key absent.
  def test_point_time_inputs
    time = Time.utc(2026, 12, 24, 0, 0, 0, 123456)
    from_time = Snails::OTLP::Metrics.point(1, time)
    assert_equal (time.to_i * 1000000000 + 123456000).to_s, from_time["timeUnixNano"]
    assert_equal false, from_time.key?("attributes")
    from_string = Snails::OTLP::Metrics.point(2, "1700000000000000000")
    assert_equal "1700000000000000000", from_string["timeUnixNano"]
    assert_equal "2", from_string["asInt"]
    from_integer = Snails::OTLP::Metrics.point(3, 1700000000000000000)
    assert_equal "1700000000000000000", from_integer["timeUnixNano"]
  end

  # Bad values, times, units, names, descriptions, points, attributes,
  # temporality, monotonic flags, and containers fail at the entry.
  def test_invalid_inputs_fail_at_entry
    point = Snails::OTLP::Metrics.point(1, 1)
    bad = 0
    bad += 1 if rejected { Snails::OTLP::Metrics.point(1.0 / 0.0, 1) }
    bad += 1 if rejected { Snails::OTLP::Metrics.point(1, "not-nanos") }
    bad += 1 if rejected { Snails::OTLP::Metrics.point(1, -1) }
    bad += 1 if rejected { Snails::OTLP::Metrics.point(1, 1, { "bad" => [] }) }
    bad += 1 if rejected { Snails::OTLP::Metrics.gauge_entry("", "1", nil, [ point ]) }
    bad += 1 if rejected { Snails::OTLP::Metrics.gauge_entry("m", "", nil, [ point ]) }
    bad += 1 if rejected { Snails::OTLP::Metrics.gauge_entry("m", "1", "", [ point ]) }
    bad += 1 if rejected { Snails::OTLP::Metrics.gauge_entry("m", "1", nil, []) }
    bad += 1 if rejected { Snails::OTLP::Metrics.sum_entry("m", "1", nil, [ point ], temporality: :bad, monotonic: true) }
    assert_equal 9, bad
  end
end

FixtureRunner.run(OtlpMetricsTest, [
  "test_gauge_entry_and_point_encoding",
  "test_sum_entry_encodes_temporality_and_monotonic",
  "test_body_wraps_resource_and_scope_metrics",
  "test_point_time_inputs",
  "test_invalid_inputs_fail_at_entry"
])
