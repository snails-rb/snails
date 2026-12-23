# frozen_string_literal: true

# Pure OTLP metrics JSON builder: resourceMetrics → scopeMetrics → metrics.
# It owns the wire shape and the number/time/attribute encodings only; metric
# names, units, scheduling, and transport stay with their callers.
module Snails
  module OTLP
    module Metrics
      # OTLP aggregation temporality codes: delta=1, cumulative=2.
      TEMPORALITY_DELTA = 1
      TEMPORALITY_CUMULATIVE = 2

      # Build one metrics request body from the resource attributes and the
      # scopeMetrics entries already assembled by the caller. Nil resource
      # attributes are omitted; unsupported attribute values fail here instead
      # of being dropped or stringified.
      #
      # @param resource_attributes [Hash{String => Object}] the shared resource fields
      # @param scope_metrics [Array<Hash{String => Object}>] the OTLP scopeMetrics array
      # @return [Hash{String => Object}] the OTLP metrics JSON body
      # @raise [ArgumentError] resource_attributes is not a Hash, scope_metrics
      #   is not an Array, or an attribute value is not encodable
      # @example
      #   Snails::OTLP::Metrics.body(
      #     { "service.name" => "api" },
      #     [ { "scope" => { "name" => "my.metrics" }, "metrics" => [] } ]
      #   )
      def self.body(resource_attributes, scope_metrics)
        if !resource_attributes.is_a?(Hash)
          raise ArgumentError, "OTLP metrics resource_attributes must be a Hash, got " + resource_attributes.class.name
        end
        if !scope_metrics.is_a?(Array)
          raise ArgumentError, "OTLP metrics scope_metrics must be an Array, got " + scope_metrics.class.name
        end
        {
          "resourceMetrics" => [
            {
              "resource" => { "attributes" => attributes(resource_attributes) },
              "scopeMetrics" => scope_metrics
            }
          ]
        }
      end

      # Build one gauge metric entry around points built with `point`.
      #
      # @param name [String] the metric name
      # @param unit [String] the unit — `1` for dimensionless values
      # @param description [String, nil] the English metric description; nil omits it
      # @param data_points [Array<Hash{String => Object}>] non-empty points from `point`
      # @return [Hash{String => Object}] the OTLP metric entry
      # @raise [ArgumentError] a bad name, unit, description, or empty/non-array points
      def self.gauge_entry(name, unit, description, data_points)
        validate_entry(name, unit, description, data_points)
        entry = base_entry(name, unit, description)
        entry["gauge"] = { "dataPoints" => data_points }
        entry
      end

      # Build one sum metric entry around points built with `point`.
      # Temporality is explicit (`:delta` or `:cumulative`) and monotonicity
      # must be a boolean, so a caller never relies on an OTLP default.
      #
      # @param name [String] the metric name
      # @param unit [String] the unit — `1` for dimensionless values
      # @param description [String, nil] the English metric description; nil omits it
      # @param data_points [Array<Hash{String => Object}>] non-empty points from `point`
      # @param temporality [Symbol] `:delta` or `:cumulative`
      # @param monotonic [Boolean] whether the sum only increases
      # @return [Hash{String => Object}] the OTLP metric entry
      # @raise [ArgumentError] a bad name, unit, description, points,
      #   temporality, or monotonic flag
      def self.sum_entry(name, unit, description, data_points, temporality:, monotonic:)
        validate_entry(name, unit, description, data_points)
        code = temporality_code(temporality)
        if monotonic != true && monotonic != false
          raise ArgumentError, "OTLP metrics sum monotonic must be true or false, got " + monotonic.inspect
        end
        entry = base_entry(name, unit, description)
        entry["sum"] = {
          "aggregationTemporality" => code,
          "isMonotonic" => monotonic,
          "dataPoints" => data_points
        }
        entry
      end

      # Build one number data point. `time` accepts a Time or a decimal
      # Unix-nanosecond String/Integer. Integer values encode as `asInt`
      # strings and Float values as `asDouble`; other value types fail at the
      # entry. Data point attributes use the same AnyValue encoding as the
      # resource attributes; nil attributes are omitted.
      #
      # @param value [Integer, Float] the point value
      # @param time [Time, String, Integer] the point timestamp
      # @param attributes [Hash{String => Object}, nil] optional low-cardinality labels
      # @return [Hash{String => Object}] the OTLP NumberDataPoint
      # @raise [ArgumentError] a non-numeric/non-finite value, a bad time, an
      #   unencodable attribute, or non-Hash attributes
      def self.point(value, time, attributes = nil)
        if !value.is_a?(Integer) && !value.is_a?(Float)
          raise ArgumentError, "OTLP metrics point value must be an Integer or Float, got " + value.class.name
        end
        if value.is_a?(Float) && !value.finite?
          raise ArgumentError, "OTLP metrics point value must be finite, got " + value.inspect
        end
        if !attributes.nil? && !attributes.is_a?(Hash)
          raise ArgumentError, "OTLP metrics point attributes must be a Hash or nil, got " + attributes.class.name
        end
        out = { "timeUnixNano" => time_unix_nano(time) }
        if value.is_a?(Float)
          out["asDouble"] = value
        else
          out["asInt"] = value.to_s
        end
        if !attributes.nil?
          encoded = attributes_value(attributes)
          out["attributes"] = encoded unless encoded.empty?
        end
        out
      end

      # private on purpose: these serve the entry validation and OTLP encoding.
      def self.validate_entry(name, unit, description, data_points)
        if !name.is_a?(String) || name.empty?
          raise ArgumentError, "OTLP metrics name must be a non-empty String, got " + name.inspect
        end
        if !unit.is_a?(String) || unit.empty?
          raise ArgumentError, "OTLP metrics unit must be a non-empty String, got " + unit.inspect
        end
        if !description.nil? && (!description.is_a?(String) || description.empty?)
          raise ArgumentError, "OTLP metrics description must be a non-empty String or nil, got " + description.inspect
        end
        if !data_points.is_a?(Array) || data_points.empty?
          raise ArgumentError, "OTLP metrics data_points must be a non-empty Array"
        end
        data_points.each do |data_point|
          if !data_point.is_a?(Hash)
            raise ArgumentError, "OTLP metrics data_points entries must be Hashes, got " + data_point.class.name
          end
        end
      end

      def self.base_entry(name, unit, description)
        entry = { "name" => name, "unit" => unit }
        entry["description"] = description unless description.nil?
        entry
      end

      def self.temporality_code(temporality)
        if temporality == :delta
          TEMPORALITY_DELTA
        elsif temporality == :cumulative
          TEMPORALITY_CUMULATIVE
        else
          raise ArgumentError, "OTLP metrics sum temporality must be :delta or :cumulative, got " + temporality.inspect
        end
      end

      def self.time_unix_nano(time)
        if time.is_a?(Time)
          (time.to_i * 1000000000 + time.usec * 1000).to_s
        elsif time.is_a?(Integer)
          if time < 0
            raise ArgumentError, "OTLP metrics point time must be non-negative nanoseconds, got " + time.inspect
          end
          time.to_s
        elsif time.is_a?(String)
          if time.empty? || !/\A[0-9]+\z/.match?(time)
            raise ArgumentError, "OTLP metrics point time must be decimal Unix nanoseconds, got " + time.inspect
          end
          time
        else
          raise ArgumentError, "OTLP metrics point time must be a Time or Unix nanoseconds, got " + time.class.name
        end
      end

      def self.attributes_value(fields)
        out = []
        fields.each do |name, value|
          next if value.nil?
          key = name.to_s
          if key.empty?
            raise ArgumentError, "OTLP metrics attribute key must be non-empty"
          end
          out << { "key" => key, "value" => any_value(value, key) }
        end
        out
      end

      def self.attributes(fields)
        attributes_value(fields)
      end

      def self.any_value(value, key)
        if value.is_a?(String)
          { "stringValue" => value }
        elsif value.is_a?(Integer)
          { "intValue" => value.to_s }
        elsif value.is_a?(Float)
          if !value.finite?
            raise ArgumentError, "OTLP metrics attribute " + key + " must be finite, got " + value.inspect
          end
          { "doubleValue" => value }
        elsif value == true || value == false
          { "boolValue" => value }
        else
          raise ArgumentError, "OTLP metrics attribute " + key + " has unsupported value type " + value.class.name
        end
      end

      private_class_method :validate_entry, :base_entry, :temporality_code,
                           :time_unix_nano, :attributes_value, :attributes, :any_value
    end
  end
end
