# frozen_string_literal: true

# The OTLP/HTTP metrics transport: endpoint, token, `v1/metrics` path, and
# the shared session/retry contract. The reporter owns the batch cadence; this
# transport sends one already-built body and maps the shared error class.
module Snails
  class Metrics
    class OTLPTransport
      # the failure raised for a non-2xx response; the shared helper's error
      # class keeps log, trace, and metric delivery errors distinguishable.
      class DeliveryError < Snails::OTLP::DeliveryError
      end

      # configure the destination. The endpoint is the receiver's base URL;
      # the shared helper appends `v1/metrics`. The token is sent as
      # `Authorization: Bearer`. Both are validated here so a typo fails at
      # boot rather than on the first batch.
      #
      # @param endpoint [String] the base `http` or `https` URL
      # @param token [String] the ingest token
      # @raise [ArgumentError] endpoint or token is empty or malformed
      def initialize(endpoint:, token:)
        @http = Snails::OTLP::HTTP.new(endpoint: endpoint, token: token, path: "v1/metrics")
      end

      # the resolved metrics URL, for diagnostics and tests.
      #
      # @api internal
      # @return [URI] the full endpoint URL
      def url
        @http.url
      end

      # drop the parent's HTTP session in a forked child.
      #
      # @return [void]
      def after_fork
        @http.after_fork
      end

      # post one encoded OTLP metrics batch with the shared HTTP retry policy.
      #
      # @param body [Hash] the OTLP metrics JSON structure
      # @return [Boolean] true when the receiver returns a 2xx response
      # @raise [DeliveryError] the receiver rejected the batch, or the retry
      #   budget ran out
      def send_encoded(body)
        begin
          @http.send_encoded(body)
        rescue Snails::OTLP::DeliveryError => failure
          raise DeliveryError.new(failure.message, failure.status)
        end
      end
    end
  end
end
