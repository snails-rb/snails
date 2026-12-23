# frozen_string_literal: true

# The standard observability wiring for an app: one declaration in
# `config/environment.rb` turns on OTLP log, trace, and worker metrics
# delivery with the common identity fields and the protocol announcement
# attached. The endpoint and token still come from the deployment,
# announcements still ride the shared resource attributes, and an app that
# needs its own transport behavior wraps the default instead of rebuilding
# the wiring.
module Snails
  module Observability
    # turn on OTLP log and trace delivery to one receiver. Both transports
    # are built (and their endpoint and token validated) before anything is
    # assigned, so a malformed receiver fails at boot with no half-wired
    # logger. The endpoint is the receiver's base URL; each transport
    # appends its own OTLP path.
    #
    # @param endpoint [String] the receiver's base `http` or `https` URL
    # @param token [String] the ingest token the receiver expects
    # @param host_name [String, nil] the stable host name for the resource
    #   attributes; nil keeps the logger's current host name
    # @param capabilities [Array[String]] the domain event names this app
    #   can emit, announced beside the core events
    # @param logger_transport [untyped] a class whose `new(inner)` wraps
    #   the default log transport, like a mail delivery method class; nil
    #   sends logs through the default transport unwrapped
    # @raise [ArgumentError] the endpoint or token is malformed, a
    #   capability name is malformed, or the wrapper cannot be built
    # @return [void]
    def self.configure(endpoint:, token:, host_name: nil, capabilities: [], logger_transport: nil)
      if !logger_transport.nil? && !logger_transport.is_a?(Class) && !logger_transport.respond_to?(:new)
        raise ArgumentError, "Snails::Observability.configure logger_transport expects a class answering new, got " + logger_transport.class.name
      end

      log_transport = Snails::Logger::OTLPTransport.new(endpoint: endpoint, token: token)
      tracer_transport = Snails::Tracer::OTLPTransport.new(endpoint: endpoint, token: token)
      metrics_transport = Snails::Metrics::OTLPTransport.new(endpoint: endpoint, token: token)
      log_transport = logger_transport.new(log_transport) unless logger_transport.nil?

      Snails.logger.transport = log_transport
      Snails.tracer.transport = tracer_transport
      Snails.metrics.transport = metrics_transport
      Snails.logger.host_name = host_name unless host_name.nil?
      OTLP::Protocol.capabilities = capabilities
    end
  end
end
