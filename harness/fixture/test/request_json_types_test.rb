require_relative "test_helper"
require_relative "harness_runner"
require_relative "support/request"

# JSON scalar types in the params views. A JSON body keeps Integer, Float,
# true, false, and nil values in both `params` and `request.request_parameters`;
# urlencoded and query values stay Strings. The dispatcher is the real one, so
# the body parser, the merge order, and the probe controller run together.
class RequestJsonTypesTest < TestBase
  include TestRequest

  def dispatch(method, path, query, content_type, body)
    res = Tep::Response.new
    Snails::Main.dispatch(build_request(method, path, query, content_type, body), res)
    res
  end

  def parsed(res)
    JSON.parse(res.body)
  end

  # A JSON object body keeps every scalar type in both params views, including
  # nested objects and arrays with mixed scalar values.
  def test_json_scalar_types_survive_in_params_and_body_view
    body = '{"limit":5,"ratio":0.5,"dry":false,"note":null,"nested":{"n":2},"items":[1,false,null]}'
    res = dispatch("POST", "/request-probe", "", "application/json", body)
    assert_equal 200, res.status

    data = parsed(res)
    assert_equal 5, data["limit"]
    assert_equal true, data["limit_is_integer"]
    assert_equal 0.5, data["ratio"]
    assert_equal true, data["ratio_is_float"]
    assert_equal false, data["dry"]
    assert_equal true, data["note_is_nil"]
    assert_equal({ "n" => 2 }, data["nested"])
    assert_equal [ 1, false, nil ], data["items"]

    assert_equal 5, data["body_limit"]
    assert_equal true, data["body_limit_is_integer"]
    assert_equal true, data["body_note_is_nil"]
  end

  # A query value still wins over the body in `params` and is a String there;
  # the body-only view keeps the typed body value.
  def test_query_override_keeps_the_body_view_typed
    res = dispatch("POST", "/request-probe", "limit=10", "application/json", '{"limit":5}')
    assert_equal 200, res.status

    data = parsed(res)
    assert_equal "10", data["limit"]
    assert_equal false, data["limit_is_integer"]
    assert_equal 5, data["body_limit"]
    assert_equal true, data["body_limit_is_integer"]
  end

  # Urlencoded body values stay Strings in both views.
  def test_form_body_values_stay_strings
    res = dispatch("POST", "/request-probe", "", "application/x-www-form-urlencoded", "limit=5&dry=false")
    assert_equal 200, res.status

    data = parsed(res)
    assert_equal "5", data["limit"]
    assert_equal false, data["limit_is_integer"]
    assert_equal "false", data["dry"]
    assert_equal "5", data["body_limit"]
    assert_equal false, data["body_limit_is_integer"]
  end
end

FixtureRunner.run(RequestJsonTypesTest, [
  "test_json_scalar_types_survive_in_params_and_body_view",
  "test_query_override_keeps_the_body_view_typed",
  "test_form_body_values_stay_strings"
])
