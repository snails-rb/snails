require_relative "test_helper"
require_relative "harness_runner"
require_relative "support/request"

# `ActionDispatch::RemoteIp` — the client IP behind reverse proxies. The
# walk starts at the nearest proxy's entry and stops at the first address
# that is not a trusted proxy, so a client-supplied prefix further left
# never wins. `X-Forwarded-For` is the chain that wins whenever it carries
# a usable address; the RFC 7239 `Forwarded` chain walks only as the
# fallback behind it, never merged with it and never raising over a
# conflict. The dispatch cases cover the same rule at the request
# boundary: a proxied request's `remote_ip` is the forwarded client.
Snails.env = "test"

class ActionDispatchRemoteIpTest < TestBase
  include TestRequest

  def calculate(forwarded_for, remote_addr, proxies = nil, forwarded = nil)
    ActionDispatch::RemoteIp.calculate(
      forwarded_for,
      remote_addr,
      proxies.nil? ? ActionDispatch::RemoteIp.trusted_proxies : proxies,
      forwarded: forwarded
    )
  end

  # The `.rbs` seed types the setter argument as an Array, so a non-Array
  # surfaces as a type error from the typed call before the guard runs;
  # a malformed entry surfaces as the ArgumentError the guard raises.
  def assert_argument_error
    raised = false
    begin
      yield
    rescue ArgumentError, TypeError
      raised = true
    end
    assert_equal true, raised
  end

  # No forwarded header, no walk: the peer the server saw stands, which is
  # the pre-proxy behavior local development relies on.
  def test_without_a_forwarded_header_the_peer_stands
    assert_equal "203.0.113.9", calculate(nil, "203.0.113.9")
    assert_equal "203.0.113.9", calculate("", "203.0.113.9")
  end

  # One private proxy in front: its address is trusted by default, so the
  # forwarded client it observed is the answer. The three-argument call
  # without `forwarded:` stays working for existing callers.
  def test_a_single_private_proxy_yields_the_forwarded_client
    assert_equal "198.51.100.7", calculate("198.51.100.7", "10.0.0.9")
    assert_equal "198.51.100.7", ActionDispatch::RemoteIp.calculate(
      "198.51.100.7", "10.0.0.9", ActionDispatch::RemoteIp.trusted_proxies)
  end

  # A spoofed prefix further left never wins: the walk stops at the first
  # untrusted address from the right, which is the last address a trusted
  # proxy actually observed.
  def test_the_walk_stops_at_the_first_untrusted_address_from_the_right
    assert_equal "198.51.100.7", calculate("1.2.3.4, 198.51.100.7, 10.0.0.2", "10.0.0.9")
  end

  # Every hop trusted (a purely internal chain): the leftmost forwarded
  # address is the furthest known origin, so it stands.
  def test_when_every_hop_is_trusted_the_leftmost_forwarded_address_stands
    assert_equal "10.0.0.3", calculate("10.0.0.3, 10.0.0.2", "10.0.0.9")
  end

  # Malformed entries — junk a client appended, or a CIDR range smuggled
  # into the header — are dropped before the walk and cannot break it.
  def test_malformed_entries_are_dropped_before_the_walk
    assert_equal "198.51.100.7", calculate("garbage, 10.0.0.0/8, 198.51.100.7", "10.0.0.9")
    assert_equal "203.0.113.9", calculate("garbage", "203.0.113.9")
  end

  # `X-Forwarded-For` carries the answer, so a `Forwarded` header next
  # to it is not consulted at all: the documented edge proxies set the
  # former themselves and pass the latter through untouched, so the
  # untouched one must never outrank the set one.
  def test_the_x_forwarded_for_chain_wins_over_forwarded
    assert_equal "198.51.100.7", calculate("198.51.100.7", "10.0.0.9", nil, "for=203.0.113.1")
  end

  # No usable `X-Forwarded-For` address: the standard `Forwarded` chain
  # walks exactly like it — past the trusted hop to the client that hop
  # observed. The envelope builder reads the same fallback.
  def test_forwarded_fallback_walks_the_standard_chain
    forwarded = "for=198.51.100.7;proto=https, for=10.0.0.2"
    assert_equal "198.51.100.7", calculate(nil, "10.0.0.9", nil, forwarded)
    assert_equal "198.51.100.7", calculate("garbage", "10.0.0.9", nil, forwarded)
    built = ActionDispatch::Request.for({"REMOTE_ADDR" => "10.0.0.9", "HTTP_FORWARDED" => forwarded})
    assert_equal "198.51.100.7", built.remote_ip
  end

  # A client that prepends entries to `Forwarded` loses the same way:
  # the walk stops at the first untrusted node from the right, which is
  # the last address a trusted proxy actually observed.
  def test_a_spoofed_forwarded_prefix_never_wins
    forwarded = "for=1.2.3.4, for=198.51.100.7, for=10.0.0.2"
    assert_equal "198.51.100.7", calculate(nil, "10.0.0.9", nil, forwarded)
  end

  # `unknown` and obfuscated nodes name no address, so they drop out
  # before the walk like malformed `X-Forwarded-For` entries do; a chain
  # of only those nodes leaves the peer standing.
  def test_unknown_and_obfuscated_forwarded_nodes_are_dropped
    forwarded = "for=unknown, for=_hidden, for=198.51.100.7"
    assert_equal "198.51.100.7", calculate(nil, "10.0.0.9", nil, forwarded)
    assert_equal "203.0.113.9", calculate(nil, "203.0.113.9", nil, "for=unknown, for=_hidden")
  end

  # A bracketed IPv6 node answers with the address inside the brackets;
  # the quoted port after them is not part of the address.
  def test_a_bracketed_ipv6_forwarded_node_keeps_only_the_address
    assert_equal "2001:db8::1", calculate(nil, "::1", nil, 'for="[2001:db8::1]:4711"')
  end

  # Node values may carry a port, and pair keys are case-insensitive, so
  # a quoted IPv4 node under an uppercase `FOR=` reads the same.
  def test_a_forwarded_node_may_carry_a_port_and_quotes
    assert_equal "198.51.100.7", calculate(nil, "10.0.0.9", nil, "for=198.51.100.7:1234")
    assert_equal "198.51.100.7", calculate(nil, "10.0.0.9", nil, 'FOR="198.51.100.7";Proto=https')
  end

  # A peer that is not an IP address (a hostname, an empty string) is
  # returned unchanged when nothing valid stands ahead of it.
  def test_a_non_ip_peer_is_returned_unchanged
    assert_equal "localhost", calculate(nil, "localhost")
    assert_equal "", calculate(nil, "")
  end

  # IPv6 hops walk the same way: a link-local proxy hop is trusted by
  # default, and an all-trusted chain answers its leftmost address.
  def test_an_ipv6_chain_walks_past_trusted_hops
    assert_equal "2001:db8::1", calculate("2001:db8::1, fe80::2", "::1")
    assert_equal "fe80::5", calculate("fe80::5", "fe80::1")
  end

  # An IPv4-mapped IPv6 client parses and answers with its arrived
  # spelling, so logs keep the address the proxy sent.
  def test_an_ipv4_mapped_ipv6_client_is_read
    assert_equal "::ffff:198.51.100.7", calculate("::ffff:198.51.100.7", "10.0.0.9")
  end

  # A public proxy range is believed only when the app trusts it: with the
  # defaults its rightmost address wins, with the range named the walk
  # continues to the client behind it.
  def test_custom_trusted_proxies_replace_the_default_walk
    forwarded = "198.51.100.7, 203.0.113.1"
    assert_equal "203.0.113.1", calculate(forwarded, "203.0.113.1")
    assert_equal "198.51.100.7", calculate(forwarded, "203.0.113.1", ["203.0.113.0/24"])
  end

  # The setter validates at assignment, so a typo fails at boot wiring
  # instead of quietly trusting nothing; the reader defaults to the
  # private and local ranges.
  def test_the_setter_validates_entries_at_assignment
    assert_equal "127.0.0.0/8", ActionDispatch::RemoteIp.trusted_proxies[0]
    assert_argument_error { ActionDispatch::RemoteIp.trusted_proxies = ["not-an-ip-range"] }
    assert_argument_error { ActionDispatch::RemoteIp.trusted_proxies = ["10.0.0.0/33"] }
    assert_argument_error { ActionDispatch::RemoteIp.trusted_proxies = "10.0.0.0/8" }

    ActionDispatch::RemoteIp.trusted_proxies = ["203.0.113.0/24"]
    assigned = ActionDispatch::RemoteIp.trusted_proxies
    ActionDispatch::RemoteIp.trusted_proxies = ActionDispatch::RemoteIp::TRUSTED_PROXIES
    assert_equal ["203.0.113.0/24"], assigned
    assert_equal "127.0.0.0/8", ActionDispatch::RemoteIp.trusted_proxies[0]
    assert_equal "198.51.100.7", calculate("198.51.100.7", "10.0.0.9")
  end

  # The parsers stay private: `calculate` is the only public entry, so the
  # parsing rules can change without notice.
  def test_the_parsers_stay_private
    raised = false
    begin
      ActionDispatch::RemoteIp.parse_address("203.0.113.9")
    rescue NoMethodError
      raised = true
    end
    assert_equal true, raised

    raised = false
    begin
      ActionDispatch::RemoteIp.parse_forwarded("for=203.0.113.9")
    rescue NoMethodError
      raised = true
    end
    assert_equal true, raised
  end

  # At the dispatch boundary, a request behind a private proxy carries
  # the forwarded client as `remote_ip`, not the proxy peer.
  def test_dispatch_calculates_remote_ip_behind_a_proxy
    HarnessCurrentProbeController.reset
    req = build_request("GET", "/current-probe")
    req.req_headers["x-forwarded-for"] = "198.51.100.7, 10.0.0.2"
    res = Tep::Response.new
    Snails::Main.dispatch(req, res)

    assert_equal 200, res.status
    wired = HarnessCurrentProbeController.seen_request
    assert_equal false, wired.nil?
    assert_equal "198.51.100.7", wired.remote_ip unless wired.nil?
  end

  # At the dispatch boundary, a proxy that speaks only the standard
  # `Forwarded` header still resolves `remote_ip` to the forwarded
  # client, through the same fallback the unit cases pin.
  def test_dispatch_calculates_remote_ip_from_forwarded_alone
    HarnessCurrentProbeController.reset
    req = build_request("GET", "/current-probe")
    req.req_headers["forwarded"] = "for=198.51.100.7, for=10.0.0.2"
    res = Tep::Response.new
    Snails::Main.dispatch(req, res)

    assert_equal 200, res.status
    wired = HarnessCurrentProbeController.seen_request
    assert_equal false, wired.nil?
    assert_equal "198.51.100.7", wired.remote_ip unless wired.nil?
  end
end

FixtureRunner.run(ActionDispatchRemoteIpTest, [
  "test_without_a_forwarded_header_the_peer_stands",
  "test_a_single_private_proxy_yields_the_forwarded_client",
  "test_the_walk_stops_at_the_first_untrusted_address_from_the_right",
  "test_when_every_hop_is_trusted_the_leftmost_forwarded_address_stands",
  "test_malformed_entries_are_dropped_before_the_walk",
  "test_the_x_forwarded_for_chain_wins_over_forwarded",
  "test_forwarded_fallback_walks_the_standard_chain",
  "test_a_spoofed_forwarded_prefix_never_wins",
  "test_unknown_and_obfuscated_forwarded_nodes_are_dropped",
  "test_a_bracketed_ipv6_forwarded_node_keeps_only_the_address",
  "test_a_forwarded_node_may_carry_a_port_and_quotes",
  "test_a_non_ip_peer_is_returned_unchanged",
  "test_an_ipv6_chain_walks_past_trusted_hops",
  "test_an_ipv4_mapped_ipv6_client_is_read",
  "test_custom_trusted_proxies_replace_the_default_walk",
  "test_the_setter_validates_entries_at_assignment",
  "test_the_parsers_stay_private",
  "test_dispatch_calculates_remote_ip_behind_a_proxy",
  "test_dispatch_calculates_remote_ip_from_forwarded_alone"
])
