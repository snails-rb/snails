# Harness test helper — loads the boot order and the shared test support
# (no DB configure: harness cases drive instances and never touch server or
# DB).
require_relative "../boot"
require_relative "support/assertions"
require_relative "support/captures"

class TestBase
  include TestAssertions

  def setup
  end
end
