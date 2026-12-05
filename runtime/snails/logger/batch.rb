# frozen_string_literal: true

# One delivery batch: the records plus the id every transport uses to identify
# the batch. The delivery layer creates it once and keeps it across a busy
# retry, so a local sink and the OTLP transport write the same batch id.
module Snails
  class Logger
    class Batch
      # @param id [String] the batch identity, stable across a busy retry
      # @param records [Array<Record>] the records in delivery order
      # @raise [ArgumentError] id is empty or records is empty
      def initialize(id, records)
        if !id.is_a?(String) || id.empty?
          raise ArgumentError, "Snails::Logger::Batch id must be a non-empty String"
        end
        if !records.is_a?(Array) || records.empty?
          raise ArgumentError, "Snails::Logger::Batch records must be a non-empty Array"
        end

        @id = id
        @records = records
      end

      # @return [String] the batch identity
      def id
        @id
      end

      # @return [Array<Record>] the records in delivery order
      def records
        @records
      end

      # @return [Integer] the record count
      def size
        @records.length
      end
    end
  end
end
