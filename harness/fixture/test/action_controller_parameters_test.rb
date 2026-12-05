require_relative "test_helper"
require_relative "harness_runner"

# ActionController::Parameters (core) — the request-params object the
# controller receives. Keys are Strings and values keep the type the request
# carried: JSON scalar values stay native while form, query, and path values are
# Strings. The cases cover the typed reads, Rails-compatible required-value
# semantics (false is present), the strong-parameters filter, and the
# require-plus-shape read.
class ParametersTest < TestBase
  def parameter_missing?
    begin
      yield
    rescue ActionController::ParameterMissing
      return true
    end
    false
  end

  def argument_error?
    begin
      yield
    rescue ArgumentError
      return true
    end
    false
  end

  # Request data is String-keyed: a Symbol read misses, and a Symbol key from
  # a hand-built hash is stored under its String spelling. Values keep the
  # type they were built with.
  def test_reads_string_keys_only
    params = ActionController::Parameters.new({
      "id" => "7",
      "count" => 3,
      "ratio" => 0.5,
      "active" => true,
      "empty" => nil,
      symbol_key: "value"
    })
    assert_equal "7", params["id"]
    assert_equal 3, params["count"]
    assert_equal 0.5, params["ratio"]
    assert_equal true, params["active"]
    assert_equal nil, params["empty"]
    assert_equal nil, params[:id]
    assert_equal "value", params["symbol_key"]
    assert_equal nil, params[:symbol_key]
    assert_equal true, params.is_a?(Hash)
    assert_equal true, params.key?("id")
    assert_equal false, params.key?(:id)
    assert_equal true, argument_error? { ActionController::Parameters.send(:new, "x") }
  end

  # `require` answers the key's value. A `false` value is present, matching
  # Rails; nil, a blank String, and an empty Hash/Array are refused. A
  # non-empty nested Hash is a valid value here — `expect` is the shape guard
  # for a scalar read.
  def test_require_reads_a_required_value
    params = ActionController::Parameters.new({
      "message" => "hi",
      "user" => { "name" => "ada" },
      "blank" => "",
      "nil_value" => nil,
      "empty_list" => [],
      "empty_hash" => {},
      "false_value" => false,
      "zero" => 0,
      "true_value" => true
    })
    assert_equal "hi", params.require(:message)
    assert_equal "hi", params.require("message")
    assert_equal true, params.require(:user).is_a?(ActionController::Parameters)
    assert_equal "ada", params.require(:user).require(:name)
    assert_equal false, params.require(:false_value)
    assert_equal 0, params.require(:zero)
    assert_equal true, params.require(:true_value)

    assert_equal true, parameter_missing? { params.require(:missing) }
    assert_equal true, parameter_missing? { params.require(:blank) }
    assert_equal true, parameter_missing? { params.require(:nil_value) }
    assert_equal true, parameter_missing? { params.require(:empty_list) }
    assert_equal true, parameter_missing? { params.require(:empty_hash) }
    assert_equal true, argument_error? { params.send(:require, 1) }
  end

  # `permit` answers another Parameters with String keys at every level. A
  # scalar filter keeps nil, false, and numbers; a nested Hash or Array is
  # dropped instead of passing through as a scalar.
  def test_permit_returns_string_keys
    params = ActionController::Parameters.new({
      "title" => "hi",
      "count" => 3,
      "ratio" => 0.5,
      "active" => true,
      "disabled" => false,
      "note" => nil,
      "drop" => "x",
      "user" => { "name" => "ada", "role" => "admin" },
      "tags" => [ "a" ]
    })

    permitted = params.permit(:title, :count, :ratio, :active, :disabled, :note)
    assert_equal true, permitted.is_a?(ActionController::Parameters)
    assert_equal "hi", permitted["title"]
    assert_equal 3, permitted["count"]
    assert_equal 0.5, permitted["ratio"]
    assert_equal true, permitted["active"]
    assert_equal false, permitted["disabled"]
    assert_equal true, permitted.key?("note")
    assert_equal nil, permitted["note"]
    assert_equal nil, permitted[:title]
    assert_equal false, permitted.key?("drop")

    nested = params.permit(user: [ :name ])
    assert_equal true, nested["user"].is_a?(ActionController::Parameters)
    assert_equal "ada", nested["user"]["name"]
    assert_equal nil, nested["user"]["role"]

    assert_equal "ada", params["user"].permit(:name)["name"]
    assert_equal({}, params.permit(:user))
    assert_equal({}, params.permit(:tags))
  end

  # `expect` requires and shapes in one call: a scalar key with a nested Hash
  # or Array is filtered out and then fails the required read, a `false` value
  # passes, and a nested spec answers the permitted Parameters.
  def test_expect_requires_a_scalar_shape
    params = ActionController::Parameters.new({
      "message" => "hi",
      "count" => 3,
      "disabled" => false,
      "blank" => "",
      "nil_value" => nil,
      "user" => { "name" => "ada" },
      "bad_hash" => { "x" => 1 },
      "bad_list" => [ "x" ]
    })

    assert_equal "hi", params.expect(:message)
    assert_equal 3, params.expect(:count)
    assert_equal false, params.expect(:disabled)
    assert_equal true, params.expect(user: [ :name ]).is_a?(ActionController::Parameters)
    assert_equal "ada", params.expect(user: [ :name ])["name"]

    assert_equal true, parameter_missing? { params.expect(:missing) }
    assert_equal true, parameter_missing? { params.expect(:blank) }
    assert_equal true, parameter_missing? { params.expect(:nil_value) }
    assert_equal true, parameter_missing? { params.expect(:bad_hash) }
    assert_equal true, parameter_missing? { params.expect(:bad_list) }

    values = params.expect(:message, user: [ :name ])
    assert_equal 2, values.length
    assert_equal "hi", values[0]
    assert_equal "ada", values[1]["name"]
  end

  # The filter entry rejects an unmodeled shape instead of silently dropping
  # it: a non-Symbol scalar filter, a filter name that is not a Symbol, a
  # nested spec that is neither `{}` nor an Array, and a list item that is not
  # a Symbol.
  def test_permit_rejects_unmodeled_filters
    params = ActionController::Parameters.new({ "uuid" => "u", "host_info" => { "os" => "ios" } })
    assert_equal true, argument_error? { params.permit("uuid") }, "String scalar filter"
    assert_equal true, argument_error? { params.permit({ "host_info" => {} }) }, "String filter name"
    assert_equal true, argument_error? { params.permit({ host_info: { nested: :x } }) }, "nested spec"
    assert_equal true, argument_error? { params.permit({ host_info: [ "name" ] }) }, "String list item"
    assert_equal({}, params.permit)
  end
end

FixtureRunner.run(ParametersTest, [
  "test_reads_string_keys_only",
  "test_require_reads_a_required_value",
  "test_permit_returns_string_keys",
  "test_expect_requires_a_scalar_shape",
  "test_permit_rejects_unmodeled_filters"
])
