require_relative "test_helper"
require_relative "harness_runner"
require_relative "test_database"

# A logger transport wrapper double: records the inner transport it was
# built around so the wrap seam can be asserted by identity.
class ProtocolWrapTransport
  def initialize(inner)
    @inner = inner
  end

  def inner
    @inner
  end

  def deliver(batch)
  end
end

# The protocol announcement and the standard observability declaration —
# resource attributes carry the version and capabilities by default, one
# configure call wires both transports, and a wrapper class replaces the
# sender around the default transport instead of rebuilding the wiring.
class ProtocolReportingTest < TestBase
  def setup
    Snails::OTLP::Protocol.capabilities = []
    Snails.logger.transport = nil
    Snails.tracer.transport = nil
    Snails.metrics.transport = nil
    Snails.logger.host_name = ""
  end

  def assert_argument_error(work)
    begin
      work.call
    rescue ArgumentError => e
      return e.message
    end
    raise("expected ArgumentError")
  end

  # By default the resource announces protocol v0 beside the core events,
  # including the mail events the framework itself emits, so a collector can
  # tell an older app from a silent failure.
  def test_resource_announces_protocol_by_default
    fields = Snails::OTLP::Resource.attributes
    assert_equal "v0", fields["snails.protocol.version"]
    assert_equal "request.completed,request.failed,job.finished,job.failed,job.declared,process.started,mail.failed,mail.disabled,snails.job.loop.alive,snails.job.loop.last_beat.age,snails.job.loop.busy,snails.job.loop.active_job.age", fields["snails.protocol.capabilities"]
  end

  # One configure call wires the log and trace transports to the receiver,
  # sets the host name, and announces the app's domain events beside the core
  # events.
  def test_configure_wires_transports_and_capabilities
    Snails::Observability.configure(
      endpoint: "http://127.0.0.1:4318",
      token: "secret-token",
      host_name: "api-1",
      capabilities: %w[posts.published]
    )
    assert_equal "http://127.0.0.1:4318/v1/logs", Snails.logger.transport.url.to_s
    assert_equal "http://127.0.0.1:4318/v1/traces", Snails.tracer.transport.url.to_s
    assert_equal "http://127.0.0.1:4318/v1/metrics", Snails.metrics.transport.url.to_s
    assert_equal "api-1", Snails.logger.host_name
    assert_equal "request.completed,request.failed,job.finished,job.failed,job.declared,process.started,mail.failed,mail.disabled,snails.job.loop.alive,snails.job.loop.last_beat.age,snails.job.loop.busy,snails.job.loop.active_job.age,posts.published", Snails::OTLP::Protocol.fields["snails.protocol.capabilities"]
  end

  # A wrapper class receives the default log transport as its inner sender;
  # the trace transport stays the unwrapped default.
  def test_configure_wraps_the_logger_transport
    Snails::Observability.configure(
      endpoint: "http://127.0.0.1:4318",
      token: "secret-token",
      logger_transport: ProtocolWrapTransport
    )
    assert_equal true, Snails.logger.transport.is_a?(ProtocolWrapTransport)
    assert_equal true, Snails.logger.transport.inner.is_a?(Snails::Logger::OTLPTransport)
    assert_equal true, Snails.tracer.transport.is_a?(Snails::Tracer::OTLPTransport)
  end

  # A malformed capability name is rejected at declaration time, before it
  # can ride along in every batch.
  def test_capabilities_reject_malformed_names
    message = assert_argument_error(-> {
      Snails::Observability.configure(
        endpoint: "http://127.0.0.1:4318",
        token: "secret-token",
        capabilities: %w[MailFailed]
      )
    })
    assert_equal true, message.include?("capabilities expects")
  end

  # Declaring a core event again, or the same domain event twice, does not
  # duplicate the announcement.
  def test_capabilities_dedupe_and_reset
    Snails::OTLP::Protocol.capabilities = %w[job.failed posts.published posts.published]
    assert_equal %w[request.completed request.failed job.finished job.failed job.declared process.started mail.failed mail.disabled snails.job.loop.alive snails.job.loop.last_beat.age snails.job.loop.busy snails.job.loop.active_job.age posts.published], Snails::OTLP::Protocol.capabilities
    Snails::OTLP::Protocol.capabilities = []
    assert_equal %w[request.completed request.failed job.finished job.failed job.declared process.started mail.failed mail.disabled snails.job.loop.alive snails.job.loop.last_beat.age snails.job.loop.busy snails.job.loop.active_job.age], Snails::OTLP::Protocol.capabilities
  end
end

FixtureRunner.run(ProtocolReportingTest, [
  "test_resource_announces_protocol_by_default",
  "test_configure_wires_transports_and_capabilities",
  "test_configure_wraps_the_logger_transport",
  "test_capabilities_reject_malformed_names",
  "test_capabilities_dedupe_and_reset"
])
