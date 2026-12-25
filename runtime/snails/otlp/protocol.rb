# frozen_string_literal: true

# The emission protocol this process speaks over OTLP. An app announces
# its protocol version and the event names it can emit in every batch's
# resource attributes and in its `process.started` fields, so a collector
# can tell "cannot emit this signal" (an older app) from "did not emit it"
# (a failure worth alerting on). The core event names are always announced
# because the core emits them; an app adds its own domain event names
# through `Snails::Observability.configure`.
module Snails
  module OTLP
    module Protocol
      VERSION = "v0"

      CORE_CAPABILITIES = %w[request.completed request.failed job.finished job.failed job.declared process.started mail.failed mail.disabled snails.job.loop.alive snails.job.loop.last_beat.age snails.job.loop.busy snails.job.loop.active_job.age]

      EVENT_PATTERN = /\A[a-z][a-z0-9_]*(\.[a-z][a-z0-9_]*)+\z/

      private_constant :EVENT_PATTERN

      # the protocol version every signal from this process announces.
      #
      # @api internal
      # @return [String] the protocol version
      def self.version
        VERSION
      end

      # every event name this process can emit: the core names plus the
      # domain names the app declared at configure time.
      #
      # @api internal
      # @return [Array[String]] the announced event names
      def self.capabilities
        CORE_CAPABILITIES + (@app_capabilities || [])
      end

      # declare the domain event names this app can emit, on top of the core
      # names. An empty array clears the declaration. Validation runs here so
      # a malformed name fails at boot instead of riding in every batch.
      #
      # @api internal
      # @param names [Array[String]] lowercase dot-separated event names
      # @raise [ArgumentError] names is not an array of event names
      # @return [Array[String]] the assigned domain names
      def self.capabilities=(names)
        if !names.is_a?(Array)
          raise ArgumentError, "Snails::OTLP::Protocol.capabilities expects an Array of event names, got " + names.class.name
        end

        names.each do |name|
          if !name.is_a?(String) || !EVENT_PATTERN.match?(name)
            raise ArgumentError, "Snails::OTLP::Protocol.capabilities expects lowercase dot-separated event names, got " + name.inspect
          end
        end
        @app_capabilities = names.uniq - CORE_CAPABILITIES
        names
      end

      # the two announcement values as record fields and resource attributes
      # under the same names, so both carriers send identical pairs.
      #
      # @api internal
      # @return [Hash{String => String}] the announcement fields
      def self.fields
        {
          "snails.protocol.version" => VERSION,
          "snails.protocol.capabilities" => capabilities.join(",")
        }
      end
    end
  end
end
