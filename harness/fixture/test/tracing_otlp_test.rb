require_relative "test_helper"
require_relative "harness_runner"

# The OTLP traces encoder and the shared HTTP transport paths. The golden file
# is the reference for the OTLP JSON: resource and scope fields, span fields,
# enum integers, hex ids, and nanosecond timestamps.
class TracingOtlpTest < TestBase
  GOLDEN = "../tracing/otlp_traces_golden.json"
  TRACE_ID = "0af7651916cd43dd8448eb211c80319c"
  ROOT_SPAN_ID = "b7ad6b7169203331"
  CHILD_SPAN_ID = "00f067aa0ba902b7"

  # Minimal loopback HTTP server for the OTLP sender: it answers the requested
  # number of requests on one keep-alive connection, then records whether the
  # client closes the connection within a bounded wait.
  class LoopbackHttpServer
    def initialize
      @requests = 0
      @closed = false
      @error = nil
    end

    def requests
      @requests
    end

    def closed
      @closed
    end

    def error
      @error
    end

    def serve(listener, count)
      fd = Tep::Sock.sphttp_accept(listener)
      if fd < 0
        @error = "accept failed with fd " + fd.to_s
        return
      end
      index = 0
      while index < count
        request = read_request(fd)
        if request.nil?
          @error = "connection closed before request " + (index + 1).to_s
          break
        end
        @requests = @requests + 1
        Tep::Sock.sphttp_write_str(fd, "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
        index = index + 1
      end
      @closed = wait_for_close(fd, 1000) if @error.nil?
      Tep::Sock.sphttp_close(fd)
    rescue Exception => e
      @error = e.message
    end

    def read_request(fd)
      data = +""
      header_end = nil
      while header_end.nil?
        chunk = Tep::Sock.sphttp_recv_some(fd, 4096)
        return nil if chunk.length == 0
        data << chunk
        header_end = data.index("\r\n\r\n")
      end
      head = data[0, header_end + 4]
      length = 0
      head.split("\r\n").each do |line|
        if line.downcase.start_with?("content-length:")
          length = line.split(":")[1].strip.to_i
        end
      end
      needed = header_end + 4 + length
      while data.bytesize < needed
        chunk = Tep::Sock.sphttp_recv_some(fd, 4096)
        return nil if chunk.length == 0
        data << chunk
      end
      data
    end

    def wait_for_close(fd, timeout_ms)
      Tep::Sock.sphttp_poll_reset
      slot = Tep::Sock.sphttp_poll_add(fd, 1)
      Tep::Sock.sphttp_poll_run(timeout_ms)
      return false if Tep::Sock.sphttp_poll_ready(slot) <= 0
      chunk = Tep::Sock.sphttp_recv_some(fd, 1)
      chunk.length == 0
    end
  end

  def with_loopback_server(requests)
    port = 20000 + (Tep::Sock.sphttp_getpid % 20000)
    listener = -1
    attempts = 0
    while listener < 0 && attempts < 10
      listener = Tep::Sock.sphttp_listen(port, 0)
      port += 1 if listener < 0
      attempts += 1
    end
    raise("no free port for the loopback server") if listener < 0

    server = LoopbackHttpServer.new
    thread = Thread.new { server.serve(listener, requests) }
    begin
      yield "http://127.0.0.1:" + port.to_s, server
    ensure
      Tep::Sock.sphttp_close(listener)
      thread.join
    end
  end

  def assert_argument_error(work)
    begin
      work.call
    rescue ArgumentError => e
      return e.message
    end
    raise("expected ArgumentError")
  end

  def resource
    {
      "service.name" => "example-service",
      "service.version" => "v1.2.3",
      "host.name" => "example-host",
      "process.pid" => 1234,
      "deployment.environment.name" => "production",
      "snails.version" => "v0.20.0",
      "snails.rev" => "0123456789abcdef0123456789abcdef01234567",
      "snails.trace.schema_version" => 1
    }
  end

  def root_span
    span = Snails::Tracer::Span.new(
      name: "GET /posts/:id",
      trace_id: TRACE_ID,
      span_id: ROOT_SPAN_ID,
      parent_span_id: nil,
      kind: :server,
      start_time: Time.at(1760000000, 123456).utc,
      attributes: {
        "http.request.method" => "GET",
        "url.path" => "/posts/42",
        "http.route" => "/posts/:id",
        "http.response.status_code" => 200,
        "custom.ratio" => 1.5,
        "custom.flag" => true,
        "snails.request_id" => "ab12cd34"
      }
    )
    span.add_event("payment.attempt", attributes: { "attempt" => 1 }, timestamp: Time.at(1760000000, 124000).utc)
    span.set_status(:ok)
    span.finish(end_time: Time.at(1760000000, 129999).utc)
    span
  end

  def child_span
    span = Snails::Tracer::Span.new(
      name: "SELECT posts",
      trace_id: TRACE_ID,
      span_id: CHILD_SPAN_ID,
      parent_span_id: ROOT_SPAN_ID,
      kind: :client,
      start_time: Time.at(1760000000, 123789).utc,
      attributes: {
        "db.system.name" => "sqlite",
        "db.query.summary" => "SELECT posts",
        "db.response.returned_rows" => 1
      }
    )
    span.set_status(:error, message: "db failed")
    span.finish(end_time: Time.at(1760000000, 126000).utc)
    span
  end

  def linked_span
    span = Snails::Tracer::Span.new(
      name: "LinkedJob process",
      trace_id: TRACE_ID,
      span_id: CHILD_SPAN_ID,
      parent_span_id: nil,
      kind: :consumer,
      start_time: Time.at(1760000000, 123456).utc
    )
    span.add_link(
      trace_id: TRACE_ID,
      span_id: ROOT_SPAN_ID,
      attributes: { "messaging.operation" => "publish" }
    )
    span.set_status(:ok)
    span.finish(end_time: Time.at(1760000000, 124000).utc)
    span
  end

  # The encoder matches the golden fixture: resource attributes, scope, span
  # fields, enum integers, status, event, and nanosecond times.
  def test_encoder_matches_the_golden_fixture
    encoded = Snails::Tracer::OTLPEncoder.encode([root_span, child_span], resource, "v0.20.0")
    expected = JSON.parse(File.read(GOLDEN))
    assert_equal expected, encoded
  end

  # A span link reaches OTLP as traceId, spanId, and attributes.
  def test_encoder_writes_span_links
    encoded = Snails::Tracer::OTLPEncoder.encode([ linked_span ], resource, "v0.20.0")
    span = encoded["resourceSpans"][0]["scopeSpans"][0]["spans"][0]
    links = span["links"]

    assert_equal 1, links.length
    assert_equal TRACE_ID, links[0]["traceId"]
    assert_equal ROOT_SPAN_ID, links[0]["spanId"]
    assert_equal "messaging.operation", links[0]["attributes"][0]["key"]
    assert_equal "publish", links[0]["attributes"][0]["value"]["stringValue"]
  end

  # The traces transport validates endpoint and token at boot and appends the
  # traces path itself.
  def test_tracer_transport_validates_and_uses_the_traces_path
    message = assert_argument_error(-> {
      Snails::Tracer::OTLPTransport.new(endpoint: "", token: "token")
    })
    assert_equal true, message.include?("endpoint")

    message = assert_argument_error(-> {
      Snails::Tracer::OTLPTransport.new(endpoint: "https://collector.example.com", token: "")
    })
    assert_equal true, message.include?("token")

    transport = Snails::Tracer::OTLPTransport.new(
      endpoint: "https://collector.example.com/otlp",
      token: "token"
    )
    assert_equal "https://collector.example.com/otlp/v1/traces", transport.url.to_s
  end

  # Logs use the same helper and their own path, not a copied HTTP stack.
  def test_logs_transport_uses_the_shared_helper_and_logs_path
    transport = Snails::Logger::OTLPTransport.new(
      endpoint: "https://collector.example.com/otlp/",
      token: "token"
    )
    assert_equal "https://collector.example.com/otlp/v1/logs", transport.url.to_s
  end

  # A one-shot open block closes the HTTP session when it exits and returns the
  # block's value.
  def test_open_with_block_closes_the_session_on_success
    state = nil
    value = nil
    with_loopback_server(1) do |url, server|
      state = server
      value = Snails::OTLP::HTTP.open(endpoint: url, token: "token", path: "v1/metrics") do |sender|
        assert_equal true, sender.send_encoded({ "resourceMetrics" => [] })
        :finished
      end
    end
    assert_equal :finished, value
    assert_equal 1, state.requests
    assert_nil state.error
    assert_true state.closed
  end

  # A block that raises still closes the HTTP session and lets the original
  # error escape.
  def test_open_with_block_closes_the_session_on_raise
    state = nil
    raised = nil
    with_loopback_server(1) do |url, server|
      state = server
      begin
        Snails::OTLP::HTTP.open(endpoint: url, token: "token", path: "v1/metrics") do |sender|
          assert_equal true, sender.send_encoded({ "resourceMetrics" => [] })
          raise RuntimeError, "push failed"
        end
      rescue RuntimeError => failure
        raised = failure
      end
    end
    assert_equal "push failed", raised.message
    assert_equal 1, state.requests
    assert_nil state.error
    assert_true state.closed
  end

  # A long-lived sender keeps one HTTP session across two batches; close ends
  # the session and closing twice is a no-op.
  def test_long_lived_sender_reuses_one_session_until_close
    state = nil
    first = nil
    second = nil
    with_loopback_server(2) do |url, server|
      state = server
      sender = Snails::OTLP::HTTP.new(endpoint: url, token: "token", path: "v1/metrics")
      first = sender.send_encoded({ "resourceMetrics" => [] })
      second = sender.send_encoded({ "resourceMetrics" => [] })
      sender.close
      sender.close
    end
    assert_equal true, first
    assert_equal true, second
    assert_equal 2, state.requests
    assert_nil state.error
    assert_true state.closed
  end

  # Without a block, open returns a configured sender that the caller closes.
  def test_open_without_block_returns_a_sender
    sender = Snails::OTLP::HTTP.open(
      endpoint: "https://collector.example.com/otlp",
      token: "token",
      path: "v1/metrics"
    )
    assert_equal "https://collector.example.com/otlp/v1/metrics", sender.url.to_s
    sender.close
    sender.close
  end
end

FixtureRunner.run(TracingOtlpTest, [
  "test_encoder_matches_the_golden_fixture",
  "test_encoder_writes_span_links",
  "test_tracer_transport_validates_and_uses_the_traces_path",
  "test_logs_transport_uses_the_shared_helper_and_logs_path",
  "test_open_with_block_closes_the_session_on_success",
  "test_open_with_block_closes_the_session_on_raise",
  "test_long_lived_sender_reuses_one_session_until_close",
  "test_open_without_block_returns_a_sender"
])
