module Snails
  module Harness
    # HTTP response wrapper — the surface a case reads.
    class Response
      attr_reader :status, :body, :headers

      def initialize(status, body, headers)
        @status = status
        @body = body
        @headers = headers
      end

      # every `Set-Cookie` line as its own String. `Net::HTTP` folds the
      # repeated header into one comma-joined field on `headers[]`, and
      # `Expires` dates contain commas, so the cookie lines must come from
      # `get_fields`.
      #
      # @return [Array[String]] the Set-Cookie lines, empty when none
      def set_cookies
        @headers.get_fields("set-cookie") || []
      end

      # the body as parsed JSON, or the raw body when it is not JSON.
      #
      # @return [Object, nil] the parsed value, the raw String when parsing
      #   fails, or nil for an empty body
      def parsed_body
        return nil if @body.nil? || @body.empty?

        JSON.parse(@body)
      rescue StandardError
        @body
      end
    end
  end
end
