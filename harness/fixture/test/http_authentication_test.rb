require_relative "test_helper"
require_relative "harness_runner"

# The controller HTTP authentication entry points — token/basic parsing and
# the private parser behind them.
class HttpAuthenticationTest < TestBase
  def controller_with(header)
    c = ActionController::API.new
    c.request = ActionDispatch::Request.for({ "HTTP_AUTHORIZATION" => header })
    c
  end

  # Token auth yields the token and the `key=value` options after it.
  def test_token_authentication
    c = controller_with("Token abc123; other=42")
    seen = []
    result = c.authenticate_with_http_token do |token, options|
      seen << token
      seen << options["other"]
      "ok"
    end
    assert_equal "ok", result
    assert_equal ["abc123", "42"], seen
  end

  # HTTP auth schemes are case-insensitive (RFC 7235).
  def test_token_scheme_is_case_insensitive
    ["Bearer", "bearer", "BEARER", "bEaReR", "Token", "token"].each do |scheme|
      c = controller_with(scheme + " abc123")
      result = c.authenticate_with_http_token do |token, _options|
        token
      end
      assert_equal "abc123", result
    end
  end

  # With scheme:, authenticate_with_http_token yields only for that scheme.
  # A different scheme answers nil without running the block. A matching
  # scheme in any case, including a custom name such as DPoP, still yields
  # the token and options.
  def test_token_authentication_restricts_the_scheme
    seen = []
    c = controller_with("Token abc123")
    result = c.authenticate_with_http_token(scheme: "Bearer") do |token, _options|
      seen << token
      "unexpected"
    end
    assert_equal nil, result
    assert_equal [], seen

    bearer = controller_with("bearer abc123; scope=read")
    answer = bearer.authenticate_with_http_token(scheme: "Bearer") do |token, options|
      [token, options["scope"]]
    end
    assert_equal ["abc123", "read"], answer

    dpop = controller_with("DPOP abc123")
    dpop_result = dpop.authenticate_with_http_token(scheme: "DPoP") do |token, _options|
      token
    end
    assert_equal "abc123", dpop_result
  end

  def test_token_challenge_defaults
    ["Token", "Bearer"].each do |scheme|
      c = controller_with(scheme + " abc123")
      result = c.authenticate_or_request_with_http_token do |token, _options|
        token
      end
      assert_equal "abc123", result
      assert_equal false, c.performed?
    end

    c = controller_with("")
    c.authenticate_or_request_with_http_token { |_token, _options| "unexpected" }
    assert_equal 401, c.status
    assert_equal "Token realm=\"Application\"", c.headers["WWW-Authenticate"]
    assert_equal "text/plain; charset=utf-8", c.content_type
    assert_equal "HTTP Token: Access denied.\n", c.body
  end

  def test_token_challenge_restricts_the_scheme
    c = controller_with("Token abc123")
    result = c.authenticate_or_request_with_http_token("trail", scheme: "Bearer") do |_token, _options|
      "unexpected"
    end
    assert_equal nil, result
    assert_equal 401, c.status
    assert_equal "Bearer realm=\"trail\"", c.headers["WWW-Authenticate"]

    bearer = controller_with("bearer abc123; scope=read")
    answer = bearer.authenticate_or_request_with_http_token("trail", scheme: "Bearer") do |token, options|
      [token, options["scope"]]
    end
    assert_equal ["abc123", "read"], answer
    assert_equal false, bearer.performed?

    denied = controller_with("Bearer abc123")
    denied.authenticate_or_request_with_http_token("trail", scheme: "Bearer") { |_token, _options| false }
    assert_equal 401, denied.status
    assert_equal "Bearer realm=\"trail\"", denied.headers["WWW-Authenticate"]
  end

  def test_token_challenge_with_custom_message
    c = controller_with("")
    c.request_http_token_authentication("trail", "Expired", scheme: "Bearer")
    assert_equal "Bearer realm=\"trail\"", c.headers["WWW-Authenticate"]
    assert_equal 401, c.status
    assert_equal "Expired", c.body
    assert_equal true, c.performed?
  end

  # An empty or spaced scheme raises ArgumentError at each public token
  # entry instead of never matching a request or corrupting the challenge.
  def test_token_scheme_rejects_invalid_values
    expected = "scheme: must be a single HTTP auth-scheme token such as \"Bearer\""
    ["", "Bear er", "Bearer\tToken"].each do |scheme|
      message = ""
      begin
        controller_with("Bearer abc123").authenticate_with_http_token(scheme: scheme) { |_t, _o| "unexpected" }
      rescue ArgumentError => e
        message = e.message
      end
      assert_equal expected, message

      message = ""
      begin
        controller_with("Bearer abc123").authenticate_or_request_with_http_token("trail", scheme: scheme) { |_t, _o| "unexpected" }
      rescue ArgumentError => e
        message = e.message
      end
      assert_equal expected, message

      direct = controller_with("")
      message = ""
      begin
        direct.request_http_token_authentication("trail", scheme: scheme)
      rescue ArgumentError => e
        message = e.message
      end
      assert_equal expected, message
      assert_equal false, direct.performed?
    end
  end

  # Basic auth yields the decoded user and password, split at the first colon.
  def test_basic_authentication
    c = controller_with("Basic " + Base64.strict_encode64("alice:secret"))
    seen = []
    result = c.authenticate_with_http_basic do |user, password|
      seen << user
      seen << password
      "ok"
    end
    assert_equal "ok", result
    assert_equal ["alice", "secret"], seen
  end

  # The parser helpers are private instance methods; an app calling one from
  # outside is refused.
  def test_parser_helpers_are_private
    c = controller_with("Token x")
    message = ""
    begin
      c.token_from("Token x")
    rescue NoMethodError => e
      message = e.message
    end
    assert_equal true, message.include?("private method")
  end
end

FixtureRunner.run(HttpAuthenticationTest, [
  "test_token_authentication",
  "test_token_scheme_is_case_insensitive",
  "test_token_authentication_restricts_the_scheme",
  "test_token_challenge_defaults",
  "test_token_challenge_restricts_the_scheme",
  "test_token_challenge_with_custom_message",
  "test_token_scheme_rejects_invalid_values",
  "test_basic_authentication",
  "test_parser_helpers_are_private"
])
