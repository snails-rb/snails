require_relative "test_helper"
require_relative "harness_runner"

# A metrics sink that records every body the reporter sends; no socket is
# needed for the reporter lifecycle contract.
class WorkerMetricsSink
  BODIES = []

  def self.send_encoded(body)
    BODIES << body
    true
  end
end

# Snails::Metrics (core) — the worker loop metrics body and its reporter.
# Cases cover the catalog shaped gauges for alive, last_beat.age, busy, and
# active_job.age (only while busy), the entry validation, and the background
# reporter pushing through the configured transport and stopping cleanly.
class WorkerMetricsTest < TestBase
  def setup
    Snails.metrics.stop_worker_reporter
    Snails.metrics.transport = nil
    WorkerMetricsSink::BODIES.clear
    ActiveJob::Health::LOOPS.clear
  end

  def metric_by_name(metrics, name)
    found = nil
    metrics.each do |metric|
      if metric["name"] == name
        found = metric
      end
    end
    found
  end

  def attribute_value(point, key)
    found = nil
    point["attributes"].each do |attribute|
      if attribute["key"] == key
        found = attribute["value"]
      end
    end
    found
  end

  def snapshot
    {
      "process_token" => "tok-1",
      "loops" => [
        {
          "name" => "scheduler", "kind" => "scheduler", "index" => 0, "alive" => true,
          "last_beat_age" => 0.5, "state" => "idle", "job" => nil, "restarts" => 0
        },
        {
          "name" => "worker_0", "kind" => "worker", "index" => 0, "alive" => true,
          "last_beat_age" => 30.0, "state" => "busy",
          "job" => { "name" => "LongJob", "id" => 7, "started_age" => 30.0 }, "restarts" => 0
        },
        {
          "name" => "worker_1", "kind" => "worker", "index" => 1, "alive" => false,
          "last_beat_age" => 120.0, "state" => "stopped", "job" => nil, "restarts" => 2
        }
      ]
    }
  end

  # The body carries the four catalog gauges with the documented units,
  # labels, and values; active_job.age is emitted only for the busy loop.
  # The resource attributes include the announced protocol metric names.
  def test_worker_metrics_body_encodes_loop_states
    time = Time.utc(2026, 12, 24, 0, 0, 0)
    body = Snails::Metrics.worker_metrics_body(snapshot, "worker", time)
    assert_equal 1, body["resourceMetrics"].length
    resource = body["resourceMetrics"][0]["resource"]
    capabilities = nil
    resource["attributes"].each do |attribute|
      if attribute["key"] == "snails.protocol.capabilities"
        capabilities = attribute["value"]["stringValue"]
      end
    end
    assert_equal true, capabilities.include?("snails.job.loop.alive")
    assert_equal true, capabilities.include?("snails.job.loop.last_beat.age")
    scope = body["resourceMetrics"][0]["scopeMetrics"][0]
    assert_equal "snails.metrics", scope["scope"]["name"]
    metrics = scope["metrics"]
    assert_equal 4, metrics.length

    alive = metric_by_name(metrics, "snails.job.loop.alive")
    assert_equal "1", alive["unit"]
    points = alive["gauge"]["dataPoints"]
    assert_equal 3, points.length
    assert_equal "1", points[0]["asInt"]
    assert_equal "1", points[1]["asInt"]
    assert_equal "0", points[2]["asInt"]
    assert_equal "worker", attribute_value(points[1], "snails.role")["stringValue"]
    assert_equal "worker", attribute_value(points[1], "snails.loop.kind")["stringValue"]
    assert_equal "0", attribute_value(points[1], "snails.loop.index")["intValue"]
    assert_equal (time.to_i * 1000000000).to_s, points[0]["timeUnixNano"]

    beat = metric_by_name(metrics, "snails.job.loop.last_beat.age")
    assert_equal "s", beat["unit"]
    beat_points = beat["gauge"]["dataPoints"]
    assert_equal 3, beat_points.length
    assert_equal 0.5, beat_points[0]["asDouble"]
    assert_equal 30.0, beat_points[1]["asDouble"]
    assert_equal 120.0, beat_points[2]["asDouble"]

    busy = metric_by_name(metrics, "snails.job.loop.busy")
    assert_equal "1", busy["unit"]
    busy_points = busy["gauge"]["dataPoints"]
    assert_equal 3, busy_points.length
    assert_equal "0", busy_points[0]["asInt"]
    assert_equal "1", busy_points[1]["asInt"]
    assert_equal "0", busy_points[2]["asInt"]

    active = metric_by_name(metrics, "snails.job.loop.active_job.age")
    assert_equal "s", active["unit"]
    active_points = active["gauge"]["dataPoints"]
    assert_equal 1, active_points.length
    assert_equal 30.0, active_points[0]["asDouble"]
    assert_equal "worker", attribute_value(active_points[0], "snails.loop.kind")["stringValue"]
    assert_equal "0", attribute_value(active_points[0], "snails.loop.index")["intValue"]
  end

  # Empty loops produce no body; bad snapshots, roles, and non-transport
  # destinations fail at the entry.
  def test_worker_metrics_body_and_transport_validation
    assert_equal nil, Snails::Metrics.worker_metrics_body({ "loops" => [] }, "worker", Time.now.utc)
    bad = 0
    begin
      Snails::Metrics.worker_metrics_body({ "loops" => "bad" }, "worker", Time.now.utc)
    rescue ArgumentError
      bad += 1
    end
    begin
      Snails::Metrics.worker_metrics_body({ "loops" => [ "bad" ] }, "worker", Time.now.utc)
    rescue ArgumentError
      bad += 1
    end
    begin
      Snails::Metrics.worker_metrics_body({ "loops" => [] }, "bad", Time.now.utc)
    rescue ArgumentError
      bad += 1
    end
    begin
      Snails.metrics.transport = "not-a-transport"
    rescue ArgumentError
      bad += 1
    end
    begin
      Snails.metrics.start_worker_reporter(role: "bad")
    rescue ArgumentError
      bad += 1
    end
    begin
      Snails.metrics.start_worker_reporter(role: "worker", interval: 0)
    rescue ArgumentError
      bad += 1
    end
    assert_equal 6, bad
  end

  # The background reporter sends an initial batch from the live health loop
  # state, then stops its thread; with no transport it starts nothing.
  def test_worker_metrics_reporter_pushes_and_stops
    Snails.metrics.transport = WorkerMetricsSink
    ActiveJob::Health.register_loop(ActiveJob::Health::KIND_WORKER, 0)
    ActiveJob::Health.run_loop(ActiveJob::Health::KIND_WORKER, 0) do
      Snails.metrics.start_worker_reporter(role: "worker", interval: 0.05)
      attempts = 0
      while WorkerMetricsSink::BODIES.length == 0 && attempts < 200
        sleep(0.01)
        attempts = attempts + 1
      end
      Snails.metrics.stop_worker_reporter
    end
    assert_equal true, WorkerMetricsSink::BODIES.length > 0
    body = WorkerMetricsSink::BODIES[0]
    metrics = body["resourceMetrics"][0]["scopeMetrics"][0]["metrics"]
    assert_equal true, metric_by_name(metrics, "snails.job.loop.alive") != nil
    assert_equal true, metric_by_name(metrics, "snails.job.loop.last_beat.age") != nil
    assert_equal true, metric_by_name(metrics, "snails.job.loop.busy") != nil
    # No transport: start is a no-op and stop stays safe.
    Snails.metrics.transport = nil
    Snails.metrics.start_worker_reporter(role: "worker", interval: 0.05)
    Snails.metrics.stop_worker_reporter
  end
end

FixtureRunner.run(WorkerMetricsTest, [
  "test_worker_metrics_body_encodes_loop_states",
  "test_worker_metrics_body_and_transport_validation",
  "test_worker_metrics_reporter_pushes_and_stops"
])
