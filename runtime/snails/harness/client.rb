module Snails
  module Harness
    # one real HTTP request to the running server.
    #
    # @param method [Symbol] :get, :post, :put, :delete, or :options
    # @param path [String] the request path, query string included
    # @param base_url [String] the server origin the path is requested against
    # @param params [Hash, nil] query string for :get, request body for
    #   :post, :put, and :delete; :options takes none
    # @param headers [Hash, nil] plain hash of request headers
    # @param as [Symbol, nil] :json encodes the body as JSON; otherwise
    #   form-encoded
    # @return [Response] the wrapped response
    # @raise [ArgumentError] the method is not one of the five verbs, or
    #   :options is given a body
    def self.request(method, path, base_url, params, headers, as)
      if method == :options && !params.nil?
        raise ArgumentError, "Harness.request: :options takes no params"
      end
      uri = URI(base_url)
      target = path.dup
      if params && method == :get
        query = URI.encode_www_form(params)
        target += (target.include?("?") ? "&" : "?") + query
      end
      http = Net::HTTP.new(uri.host, uri.port)
      req = build_request(method, target)
      headers.each { |k, v| req[k] = v } unless headers.nil?
      if params && method != :get
        if as == :json
          req["Content-Type"] = "application/json"
          req.body = JSON.generate(params)
        else
          req.set_form_data(params)
        end
      end
      res = http.request(req)
      Response.new(res.code.to_i, res.body, res)
    end

    # The mail capture sink, relative to this target's cwd: the runner
    # executes cases in `test/`, directly under the spin root, so this
    # resolves to the root's `tmp/mail-capture.jsonl` — the file the
    # server's DeliveryLog writes in test mode from the same anchor. The test
    # runner empties the file before boot, so it holds one run's deliveries;
    # without a test runner the file is absent and the helpers return empty.
    MAIL_LOG_PATH = "../tmp/mail-capture.jsonl"

    # The Net::HTTP request object behind `Harness.request`. The verb decides
    # the class; every other argument travels on the object. An unknown verb
    # raises instead of falling back to another verb — a silent fallback would
    # send the wrong request and let the case assert the wrong thing.
    #
    # @param method [Symbol] :get, :post, :put, :delete, or :options
    # @param path [String] the request target
    # @return [Net::HTTPGenericRequest] the request the client will send
    # @raise [ArgumentError] the method is not one of the five verbs
    #
    # Private on purpose: `Harness.request` is the entry; this builder is
    # free to change without notice.
    def self.build_request(method, path)
      if method == :get
        Net::HTTP::Get.new(path)
      elsif method == :post
        Net::HTTP::Post.new(path)
      elsif method == :put
        Net::HTTP::Put.new(path)
      elsif method == :delete
        Net::HTTP::Delete.new(path)
      elsif method == :options
        Net::HTTP::Options.new(path)
      else
        raise ArgumentError, "Harness.request: unsupported method #{method.inspect} — use :get, :post, :put, :delete, or :options"
      end
    end

    private_class_method :build_request
  end
end
