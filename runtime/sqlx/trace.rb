# frozen_string_literal: true

# DB spans at the four statement entries. The helper owns the span and
# attribute contract; `Sqlx::Trace::QuerySummary` owns the low-cardinality SQL
# summary. The adapter owns the connection and the driver call.
#
# The span name is the summary. A statement without a summary is named by the
# DB system. `db.operation.name` and `db.collection.name` are not derived from
# query text because one SQL statement can carry multiple operations and
# collections; a caller that knows them from a structured query can set them
# later.
#
# The summary never carries a bound value. `db.query.text` is opt-in and only
# for the caller's parameterized SQL, so a statement whose values were rendered
# by the adapter never reaches the wire.
module Sqlx
  # @api internal
  module Trace
    # @api internal
    # Run one statement inside a DB span. Tracing off or a trace that is not
    # sampled yields nil and the block runs without span work; the block's
    # return value is preserved.
    #
    # @param sql [String] the statement as the caller wrote it
    # @param system [String] `sqlite` or `postgresql`
    # @param parameterized [Boolean] true when `sql` carries `?` placeholders
    # @yieldparam span [Snails::Tracer::Span, nil] the DB span, or nil
    # @yieldreturn [Object] the adapter's result
    # @return [Object] the block's return value
    # @raise [ArgumentError] sql is not a String
    def self.span(sql, system, parameterized = false)
      return yield(nil) unless Snails.tracer.enabled?

      summary = QuerySummary.summary(sql, system)
      name = summary.nil? ? system : summary
      attributes = { "db.system.name" => system }
      attributes["db.query.summary"] = summary unless summary.nil?
      if parameterized && Snails.tracer.db_query_text && sql.include?("?")
        attributes["db.query.text"] = sql
      end

      span = Snails.tracer.start_span(name, kind: :client, attributes: attributes)
      return yield(nil) if span.nil?

      begin
        result = yield(span)
        span.set_status(:ok)
        result
      rescue Exception => failure
        span.record_exception(failure)
        raise
      ensure
        span.finish
      end
    end

    # @api internal
    # Add one span attribute without a nil guard at every call site.
    #
    # @param span [Snails::Tracer::Span, nil] the DB span
    # @param key [String] the attribute name
    # @param value [Object] the attribute value
    # @return [void]
    def self.add_attribute(span, key, value)
      return if span.nil?

      span.set_attribute(key, value)
    end
  end
end
