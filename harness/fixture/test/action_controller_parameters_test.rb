require_relative "test_helper"
require_relative "harness_runner"

# ActionController::Parameters (core) — the request-params object the
# controller receives. The cases cover the String-only read, required values,
# the strong-parameters filter with String keys, and the require-plus-shape
# read that keeps a scalar key from carrying a nested Hash or Array.
class ParametersTest < TestBase
  def assert_equal(expected, actual, msg = nil)
    raise(msg || "expected #{expected.inspect}, got #{actual.inspect}") unless expected == actual
  end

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
  # a hand-built hash is stored under its String spelling.
  def test_reads_string_keys_only
    params = ActionController::Parameters.new({ "id" => "7", symbol_key: "value" })
    assert_equal "7", params["id"]
    assert_equal nil, params[:id]
    assert_equal "value", params["symbol_key"]
    assert_equal nil, params[:symbol_key]
    assert_equal true, params.is_a?(Hash)
    assert_equal true, params.key?("id")
    assert_equal false, params.key?(:id)
    assert_equal true, argument_error? { ActionController::Parameters.send(:new, "x") }
  end

  # `require` answers the key's value and refuses only a blank one. A non-empty
  # nested Hash is a valid value here — `expect` is the shape guard for a
  # scalar read.
  def test_require_reads_a_required_value
    params = ActionController::Parameters.new({
      "message" => "hi",
      "user" => { "name" => "ada" },
      "blank" => "",
      "empty_list" => [],
      "false_value" => false
    })
    assert_equal "hi", params.require(:message)
    assert_equal "hi", params.require("message")
    assert_equal true, params.require(:user).is_a?(ActionController::Parameters)
    assert_equal "ada", params.require(:user).require(:name)

    assert_equal true, parameter_missing? { params.require(:missing) }
    assert_equal true, parameter_missing? { params.require(:blank) }
    assert_equal true, parameter_missing? { params.require(:empty_list) }
    assert_equal true, parameter_missing? { params.require(:false_value) }
    assert_equal true, argument_error? { params.send(:require, 1) }
  end

  # `permit` answers another Parameters with String keys at every level; a
  # scalar filter drops a nested Hash or Array instead of passing it through.
  def test_permit_returns_string_keys
    params = ActionController::Parameters.new({
      "title" => "hi",
      "body" => "yo",
      "drop" => "x",
      "user" => { "name" => "ada", "role" => "admin" },
      "tags" => [ "a" ]
    })

    permitted = params.permit(:title, :body)
    assert_equal true, permitted.is_a?(ActionController::Parameters)
    assert_equal "hi", permitted["title"]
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
  # or Array is filtered out and then fails the required read, and a nested
  # spec answers the permitted Parameters.
  def test_expect_requires_a_scalar_shape
    params = ActionController::Parameters.new({
      "message" => "hi",
      "blank" => "",
      "user" => { "name" => "ada" },
      "bad_hash" => { "x" => 1 },
      "bad_list" => [ "x" ]
    })

    assert_equal "hi", params.expect(:message)
    assert_equal true, params.expect(user: [ :name ]).is_a?(ActionController::Parameters)
    assert_equal "ada", params.expect(user: [ :name ])["name"]

    assert_equal true, parameter_missing? { params.expect(:missing) }
    assert_equal true, parameter_missing? { params.expect(:blank) }
    assert_equal true, parameter_missing? { params.expect(:bad_hash) }
    assert_equal true, parameter_missing? { params.expect(:bad_list) }

    values = params.expect(:message, user: [ :name ])
    assert_equal 2, values.length
    assert_equal "hi", values[0]
    assert_equal "ada", values[1]["name"]
  end
end

FixtureRunner.run(ParametersTest, [
  "test_reads_string_keys_only",
  "test_require_reads_a_required_value",
  "test_permit_returns_string_keys",
  "test_expect_requires_a_scalar_shape"
])
