require_relative "test_helper"
require_relative "harness_runner"

# The route table is the app-facing metadata source: verb, pattern,
# controller, and action. `routes_for` is the lookup request traces and logs
# can share, and the table is read-only so an app cannot rewrite dispatch's
# input.
class RouteMetadataTest < TestBase
  # A controller/action pair can sit on more than one verb row; every match
  # comes back in table order.
  def test_routes_for_returns_every_matching_row
    rows = Snails::Main.routes_for(controller: "HarnessRequestProbeController", action: "show")
    assert_equal 2, rows.length
    assert_equal "GET", rows[0].verb
    assert_equal "POST", rows[1].verb
    assert_equal "/request-probe", rows[0].pattern
    assert_equal "/request-probe", rows[1].pattern
    assert_equal HarnessRequestProbeController, rows[0].controller
    assert_equal :show, rows[0].action
  end

  # The action is accepted as the Symbol a route row carries, without the
  # caller converting it first.
  def test_routes_for_accepts_a_symbol_action
    rows = Snails::Main.routes_for(controller: "HarnessRequestProbeController", action: :show)
    assert_equal 2, rows.length
  end

  # No route for the identity is an empty result, not a nil sentinel.
  def test_routes_for_returns_empty_when_no_route_matches
    assert_equal [], Snails::Main.routes_for(controller: "HarnessBoomController", action: "missing")
  end

  # The table and its metadata are read-only: dispatch reads the same rows,
  # and an app cannot rewrite the matcher's input.
  def test_route_table_is_frozen
    assert_equal true, Snails::Main.route_table.frozen?
    assert_equal true, Snails::Main.route_table[0].pattern.frozen?
    assert_equal true, Snails::Main.route_table[0].pattern_parts.frozen?
  end
end

FixtureRunner.run(RouteMetadataTest, [
  "test_routes_for_returns_every_matching_row",
  "test_routes_for_accepts_a_symbol_action",
  "test_routes_for_returns_empty_when_no_route_matches",
  "test_route_table_is_frozen"
])
