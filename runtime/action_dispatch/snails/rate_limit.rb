# Rack-attack-style throttles and IP blocklists over the core cache.
#
# Rules are declared by the app at boot: a throttle block returns the
# counter key for a request (or nil when the rule does not apply), and a
# blocklist block returns truthy when the request must be rejected.
# Evaluation lives with the dispatcher (see `dispatch_response`):
# blocklists first, then throttles, rendered in the app's own shape
# through the responder hooks.
#
# Counters are fixed windows in Snails.cache: each matching rule
# increments its bucket, keyed by the epoch window, so the store is
# per-process and a restart resets every window — the same premise as
# the cache itself.
module ActionDispatch
  module RateLimit
    class Rule
      attr_reader :name, :limit, :period

      def initialize(name, limit, period, block)
        @name = name
        @limit = limit
        @period = period
        @block = block
      end

      def key_for(request)
        key = @block.call(request)
        return nil if key.nil?

        text = key.to_s
        text.empty? ? nil : text
      end
    end

    # One blocklist rule: a truthy block means reject. It carries no
    # counter and no store of its own.
    class Blocklist
      attr_reader :name

      def initialize(name, block)
        @name = name
        @block = block
      end

      def matched?(request)
        !!@block.call(request)
      end
    end

    RULES = []
    BLOCKLISTS = []

    # Declare a throttle rule. The block returns the counter key for a
    # request, or nil when the rule does not apply to it.
    #
    # @param name [String] rule name, used as the counter key prefix
    # @param limit [Integer] attempts allowed per window
    # @param period [Integer] window length in seconds
    # @yieldparam request [ActionDispatch::Request] the request being evaluated
    # @return [void]
    def self.throttle(name, limit:, period:, &block)
      RULES << Rule.new(name, limit, period, block)
    end

    # Declare a blocklist rule. The block returns truthy when the
    # request must be rejected.
    #
    # @param name [String] rule name
    # @yieldparam request [ActionDispatch::Request] the request being evaluated
    # @return [void]
    def self.blocklist(name, &block)
      BLOCKLISTS << Blocklist.new(name, block)
    end

    # Every matching throttle increments its bucket; the first rule over
    # its limit wins.
    #
    # @param request [ActionDispatch::Request] the request being evaluated
    # @return [Integer, nil] seconds until the first violated rule's window
    #   resets, or nil when nothing is over
    def self.check(request)
      now = Time.now.utc.to_i
      retry_after = nil
      RULES.each do |rule|
        key = rule.key_for(request)
        next if key.nil?

        window = now / rule.period
        count = Snails.cache.increment("#{rule.name}:#{key}:#{window}", expires_in: rule.period)
        if count > rule.limit && retry_after.nil?
          retry_after = rule.period - (now % rule.period)
        end
      end
      retry_after
    end

    # Whether any blocklist rule matches this request.
    #
    # @param request [ActionDispatch::Request] the request being evaluated
    # @return [Boolean] true when a blocklist rule matches
    def self.blocked?(request)
      return true if IpBlocklist.blocked?(request.remote_ip.to_s)

      BLOCKLISTS.each do |blocklist|
        return true if blocklist.matched?(request)
      end
      false
    end

    # Evaluate the rules for one request and return the rejection to
    # send, or nil when the request may proceed. The dispatcher calls
    # this before the controller runs: blocklists (declared ranges
    # first, then blocklist rules) run before throttles, and a blocked
    # request never reaches the throttle counters.
    #
    # @param request [ActionDispatch::Request] the request being evaluated
    # @return [Array, nil] [status, headers, body] for the rejection, or
    #   nil when the request may proceed
    def self.dispatch_response(request)
      if blocked?(request)
        responder = blocklisted_responder
        if responder.nil?
          body = ActionController::JsonRender.encode({ "error" => "forbidden" })
          headers = { "Content-Type" => "application/json; charset=utf-8" }
          return [ 403, headers, body ]
        end

        return responder.call(request)
      end

      retry_after = check(request)
      return nil if retry_after.nil?

      responder = throttled_responder
      if responder.nil?
        body = ActionController::JsonRender.encode({ "error" => "too_many_requests" })
        headers = {
          "Content-Type" => "application/json; charset=utf-8",
          "Retry-After" => retry_after.to_s
        }
        return [ 429, headers, body ]
      end

      responder.call(request, retry_after)
    end

    # The rejection responder for blocklisted requests: a callable
    # receiving the request and returning [status, headers, body], or
    # nil for the default 403 JSON response.
    #
    # @return [untyped, nil] the configured responder, if any
    def self.blocklisted_responder
      @blocklisted_responder
    end

    def self.blocklisted_responder=(responder)
      @blocklisted_responder = responder
    end

    # The rejection responder for throttled requests: a callable
    # receiving the request and the retry-after seconds and returning
    # [status, headers, body], or nil for the default 429 JSON response
    # with a Retry-After header.
    #
    # @return [untyped, nil] the configured responder, if any
    def self.throttled_responder
      @throttled_responder
    end

    def self.throttled_responder=(responder)
      @throttled_responder = responder
    end

    # Declare one blocked address or CIDR range. Declarations are
    # validated here, at boot wiring time, so a typo fails immediately
    # instead of quietly never matching. IPv4-mapped IPv6 addresses
    # (`::ffff:203.0.113.9`) match IPv4 ranges.
    #
    # @param address [String] an exact address or CIDR range to reject
    # @return [void]
    # @raise [ArgumentError] the address or prefix is invalid
    def self.blocklist_ip(address)
      IpBlocklist.add(address)
    end
    private_class_method :check, :blocked?
  end
end
