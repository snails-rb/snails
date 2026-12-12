require_relative "test_helper"
require_relative "harness_runner"
require_relative "support/request"

# `ActionDispatch::RateLimit` — rack-attack-style throttles and IP
# blocklists over the core cache. Rules are declared once at load, the
# way an app declares them; the per-case cache clear in the harness
# keeps counters isolated between cases.
Snails.env = "test"

ActionDispatch::RateLimit.throttle("login/ip", limit: 2, period: 60) do |req|
  req.remote_ip if req.post? && req.path == "/login"
end

ActionDispatch::RateLimit.blocklist_ip("203.0.113.21")
ActionDispatch::RateLimit.blocklist_ip("203.0.113.31")
ActionDispatch::RateLimit.blocklist_ip("203.0.113.48/30")
ActionDispatch::RateLimit.blocklist_ip("2001:db8:abcd::/48")
ActionDispatch::RateLimit.blocklist_ip("203.0.113.99")

ActionDispatch::RateLimit.throttle("probe/ip", limit: 2, period: 60) do |req|
  req.remote_ip if req.path == "/current-probe"
end

class ActionDispatchRateLimitTest < TestBase
  include TestRequest

  def request_for(ip, method = "POST", path = "/login", cf_ip = nil)
    env = {
      "REQUEST_METHOD" => method,
      "PATH_INFO" => path,
      "REMOTE_ADDR" => ip
    }
    env["HTTP_CF_CONNECTING_IP"] = cf_ip unless cf_ip.nil?
    ActionDispatch::TestRequest.create(env)
  end

  def dispatch_get(path, ip)
    HarnessCurrentProbeController.reset
    req = build_request("GET", path)
    req.req_headers["x-forwarded-for"] = ip
    res = Tep::Response.new
    Snails::Main.dispatch(req, res)
    res
  end

  # Declarations raise ArgumentError at wiring time, so a typo fails
  # when the app boots instead of quietly never matching.
  def assert_argument_error
    raised = false
    begin
      yield
    rescue ArgumentError, TypeError
      raised = true
    end
    assert_equal true, raised
  end

  # The first two attempts pass; the third is answered 429 with the
  # seconds until its window resets in `Retry-After`.
  def test_the_third_attempt_from_one_ip_is_over_the_limit
    request = request_for("203.0.113.7")
    assert_equal nil, ActionDispatch::RateLimit.dispatch_response(request)
    assert_equal nil, ActionDispatch::RateLimit.dispatch_response(request)

    response = ActionDispatch::RateLimit.dispatch_response(request)
    assert_equal 429, response[0]
    retry_after = response[1]["Retry-After"].to_i
    assert_equal true, retry_after > 0 && retry_after <= 60
  end

  # Buckets are keyed by client address, so another address keeps its
  # own allowance while the first one is over its limit.
  def test_a_different_ip_has_its_own_bucket
    over = request_for("203.0.113.11")
    3.times { ActionDispatch::RateLimit.dispatch_response(over) }

    assert_equal nil, ActionDispatch::RateLimit.dispatch_response(request_for("203.0.113.12"))
  end

  # A request the rule does not target (other path, other method) is
  # never counted, however often it repeats.
  def test_a_request_outside_the_rule_path_is_not_counted
    3.times do
      assert_equal nil, ActionDispatch::RateLimit.dispatch_response(request_for("203.0.113.13", "POST", "/other"))
      assert_equal nil, ActionDispatch::RateLimit.dispatch_response(request_for("203.0.113.13", "GET", "/login"))
    end
  end

  # Without any forwarded header the dispatcher-calculated remote_ip
  # is the counter key: the same address shares one bucket.
  def test_the_remote_ip_is_the_key_without_the_cf_header
    request = request_for("203.0.113.14")
    assert_equal nil, ActionDispatch::RateLimit.dispatch_response(request)
    assert_equal nil, ActionDispatch::RateLimit.dispatch_response(request)
    assert_equal 429, ActionDispatch::RateLimit.dispatch_response(request)[0]
  end

  # A declared address is blocked from the first request, before any
  # throttle counter is consulted.
  def test_the_blocked_ip_is_rejected
    assert_equal 403, ActionDispatch::RateLimit.dispatch_response(request_for("203.0.113.21"))[0]
    assert_equal nil, ActionDispatch::RateLimit.dispatch_response(request_for("203.0.113.22"))
  end

  # The core reads no vendor header: the block key is the
  # dispatcher-calculated remote_ip whatever CF-Connecting-IP says, so
  # a declared remote address blocks even behind a clean CF value and a
  # declared CF value alone does not block.
  def test_the_cf_header_does_not_change_the_block_key
    assert_equal 403, ActionDispatch::RateLimit.dispatch_response(request_for("203.0.113.31", "POST", "/login", "203.0.113.32"))[0]
    assert_equal nil, ActionDispatch::RateLimit.dispatch_response(request_for("203.0.113.32", "POST", "/login", "203.0.113.31"))
  end

  # CIDR declarations cover their ranges in both families, and an
  # IPv4-mapped IPv6 client matches the IPv4 range it maps into.
  def test_blocklist_ip_matches_cidr_ranges
    assert_equal 403, ActionDispatch::RateLimit.dispatch_response(request_for("203.0.113.49"))[0]
    assert_equal nil, ActionDispatch::RateLimit.dispatch_response(request_for("203.0.113.52"))
    assert_equal 403, ActionDispatch::RateLimit.dispatch_response(request_for("2001:db8:abcd:1::1"))[0]
    assert_equal nil, ActionDispatch::RateLimit.dispatch_response(request_for("2001:db8:abce::1"))
    assert_equal 403, ActionDispatch::RateLimit.dispatch_response(request_for("::ffff:203.0.113.21"))[0]
  end

  # Declarations are validated at declaration time: junk, out-of-range
  # octets, and oversized prefixes raise instead of silently never
  # matching.
  def test_blocklist_ip_rejects_invalid_declarations
    assert_argument_error { ActionDispatch::RateLimit.blocklist_ip("not-an-ip") }
    assert_argument_error { ActionDispatch::RateLimit.blocklist_ip("999.1.1.1") }
    assert_argument_error { ActionDispatch::RateLimit.blocklist_ip("203.0.113.0/33") }
    assert_argument_error { ActionDispatch::RateLimit.blocklist_ip("2001:db8::1/129") }
  end

  # At the dispatcher boundary the rules run before the controller:
  # the third dispatch from one address is answered 429 with
  # Retry-After and never reaches the controller.
  def test_dispatch_throttles_after_the_limit
    first = dispatch_get("/current-probe", "203.0.113.61")
    assert_equal 200, first.status
    assert_equal false, HarnessCurrentProbeController.seen_request.nil?

    second = dispatch_get("/current-probe", "203.0.113.61")
    assert_equal 200, second.status

    third = dispatch_get("/current-probe", "203.0.113.61")
    assert_equal 429, third.status
    assert_equal true, !third.headers["Retry-After"].nil?
    assert_equal true, third.body.include?("too_many_requests")
    assert_equal true, HarnessCurrentProbeController.seen_request.nil?
  end

  # A custom blocklisted responder replaces the default rejection: its
  # status, headers, and body reach the response untouched.
  def test_dispatch_blocks_declared_ip_with_a_custom_responder
    begin
      ActionDispatch::RateLimit.blocklisted_responder = ->(req) { [ 403, { "Content-Type" => "application/json" }, "{\"error\":\"blocked\"}" ] }
      res = dispatch_get("/current-probe", "203.0.113.99")
      assert_equal 403, res.status
      assert_equal "{\"error\":\"blocked\"}", res.body
      assert_equal true, HarnessCurrentProbeController.seen_request.nil?
    ensure
      ActionDispatch::RateLimit.blocklisted_responder = nil
    end
  end

  # The health route is exempt: a declared address still gets its 200.
  def test_dispatch_exempts_the_health_route
    res = dispatch_get("/up", "203.0.113.99")
    assert_equal 200, res.status
  end
end

FixtureRunner.run(ActionDispatchRateLimitTest, [
  "test_the_third_attempt_from_one_ip_is_over_the_limit",
  "test_a_different_ip_has_its_own_bucket",
  "test_a_request_outside_the_rule_path_is_not_counted",
  "test_the_remote_ip_is_the_key_without_the_cf_header",
  "test_the_blocked_ip_is_rejected",
  "test_the_cf_header_does_not_change_the_block_key",
  "test_blocklist_ip_matches_cidr_ranges",
  "test_blocklist_ip_rejects_invalid_declarations",
  "test_dispatch_throttles_after_the_limit",
  "test_dispatch_blocks_declared_ip_with_a_custom_responder",
  "test_dispatch_exempts_the_health_route"
])
