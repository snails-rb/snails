# Assertions shared by the fixture cases. The method names and failure
# messages mirror the local definitions they replace, so a snapshot that
# carries a failure message does not change. The core assertions live on
# Snails::Harness::IntegrationTest; this module keeps the fixture's TestBase
# tests independent of the HTTP/DB harness.
module TestAssertions
  def assert_equal(expected, actual, message = nil)
    return if expected == actual

    raise(message || "expected #{expected.inspect}, got #{actual.inspect}")
  end

  def assert_includes(collection, object, message = nil)
    return if collection.include?(object)

    raise(message || "expected #{collection.inspect} to include #{object.inspect}")
  end

  def assert_true(value, message = nil)
    return if value == true

    raise(message || "expected true, got #{value.inspect}")
  end

  def assert_nil(value, message = nil)
    return if value.nil?

    raise(message || "expected nil, got #{value.inspect}")
  end
end
