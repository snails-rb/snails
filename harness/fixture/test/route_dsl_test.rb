require_relative "test_helper"
require_relative "harness_runner"

# RouteTable verb helpers (core, snails-core/snails/route_dsl.rb) — each
# helper builds its row with the right HTTP verb and the RESTful default
# action, an explicit action overrides that default, and the controller
# class travels on the row (instantiable through it). Pure table
# construction; no server. The fixture's own /up row is built by the
# same helpers, so the reopen + bare-call path is exercised too.
class RouteDslTest < TestBase
  # GET builds a row with the collection action as its default.
  def test_get_defaults_to_index
    row = Snails::RouteTable.get("/servers", ApplicationController)
    assert_equal "GET", row.verb
    assert_equal "/servers", row.pattern
    assert_equal :index, row.action
  end

  # POST builds a row with the creation action as its default.
  def test_post_defaults_to_create
    row = Snails::RouteTable.post("/login", ApplicationController)
    assert_equal "POST", row.verb
    assert_equal :create, row.action
  end

  # PUT builds a row with the update action as its default.
  def test_put_defaults_to_update
    row = Snails::RouteTable.put("/account/password", ApplicationController)
    assert_equal "PUT", row.verb
    assert_equal :update, row.action
  end

  # DELETE builds a row with the destruction action as its default.
  def test_delete_defaults_to_destroy
    row = Snails::RouteTable.delete("/servers/:id", ApplicationController)
    assert_equal "DELETE", row.verb
    assert_equal :destroy, row.action
  end

  # An explicit third argument overrides each helper's default action.
  def test_explicit_action_overrides_default
    assert_equal :show, Snails::RouteTable.get("/servers/:id", ApplicationController, :show).action
    assert_equal :confirm, Snails::RouteTable.post("/signup", ApplicationController, :confirm).action
  end

  # The row carries the controller class and instantiates through it.
  def test_route_row_stores_the_controller_class
    row = Snails::RouteTable.get("/servers", ApplicationController)
    assert_equal ApplicationController, row.controller
    assert_equal true, row.controller.new.is_a?(ApplicationController)
  end

  # Helpers pass no format — a row with no format gets nil.
  def test_helper_rows_carry_no_format
    row = Snails::RouteTable.get("/servers", ApplicationController)
    assert_equal nil, row.req_format
  end

  # A verb helper forwards a path constraint to its row; the row stores the
  # parameter name as a String key for the matcher.
  def test_helper_forwards_a_path_constraint
    row = Snails::RouteTable.get("/conversations/:id", ApplicationController, :show, constraints: { id: /c_[0-9a-f]{8,32}/ })
    assert_equal true, row.constraints.key?("id")
  end

  # A verb helper forwards an as: name to its row as metadata.
  def test_helper_forwards_an_as_name
    row = Snails::RouteTable.get("/servers/:id", ApplicationController, :show, as: :server)
    assert_equal :server, row.name
  end

  # No as: leaves the row's name nil.
  def test_helper_rows_have_no_name
    row = Snails::RouteTable.get("/servers", ApplicationController)
    assert_nil row.name
  end

  # A non-Symbol as: is refused when the row is built.
  def test_route_rejects_a_non_symbol_as_name
    begin
      ActionDispatch::Router::Route.new("GET", "/servers", ApplicationController, :show, as: "server")
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError for a non-Symbol as: name"
  end

  # No constraints leaves the row with an empty (not nil) constraint hash.
  def test_helper_rows_carry_no_constraints
    row = Snails::RouteTable.get("/servers", ApplicationController)
    assert_equal true, row.constraints.empty?
  end

  # The fixture's /up row is built by the core helper (reopen + bare
  # call exercised through the app's own table); /boom is the error-path
  # target the request-line test dispatches to; /db-probe is the DB-timing
  # probe; /trace-probe/:id is the route-pattern target; /body-params is the
  # POST target the body-parse test drives; /request-probe is the
  # request-metadata target; /auth-probe is the filter's 401 target.
  def test_fixture_table_row_is_built_by_the_helper
    rows = Snails::Main.route_table
    assert_equal 20, rows.length
    assert_equal "GET", rows[0].verb
    assert_equal "/up", rows[0].pattern
    assert_equal :show, rows[0].action
    assert_equal Snails::HealthController, rows[0].controller
    assert_equal "/boom", rows[1].pattern
    assert_equal HarnessBoomController, rows[1].controller
    assert_equal "/not-implemented", rows[2].pattern
    assert_equal HarnessBoomController, rows[2].controller
    assert_equal :not_implemented, rows[2].action
    assert_equal "/server-error", rows[3].pattern
    assert_equal HarnessBoomController, rows[3].controller
    assert_equal :server_error, rows[3].action
    assert_equal "/current-probe", rows[4].pattern
    assert_equal HarnessCurrentProbeController, rows[4].controller
    assert_equal "/db-probe", rows[5].pattern
    assert_equal HarnessDbProbeController, rows[5].controller
    assert_equal "/trace-probe/:id", rows[6].pattern
    assert_equal HarnessTraceProbeController, rows[6].controller
    assert_equal "/request-probe", rows[8].pattern
    assert_equal "GET", rows[8].verb
    assert_equal "/request-probe", rows[9].pattern
    assert_equal "POST", rows[9].verb
    assert_equal "/cast-error", rows[10].pattern
    assert_equal HarnessBoomController, rows[10].controller
    assert_equal :cast_error, rows[10].action
    assert_equal "/auth-probe", rows[15].pattern
    assert_equal HarnessAuthProbeController, rows[15].controller
  end

  # The fixture table declares its last rows as a bare `resources` call; the
  # composed table flattens the expansion in declaration order, so the
  # collection and member rows land after the hand rows with their format.
  def test_fixture_bare_resources_flattens_in_order
    rows = Snails::Main.route_table
    assert_equal "GET", rows[18].verb
    assert_equal "/fixture-posts", rows[18].pattern
    assert_equal :index, rows[18].action
    assert_equal :json, rows[18].req_format
    assert_equal "GET", rows[19].verb
    assert_equal "/fixture-posts/:id", rows[19].pattern
    assert_equal :show, rows[19].action
  end

  # A nested `collect` is refused instead of overwriting the outer
  # collection, and the refusal leaves collection reset: a direct
  # helper call afterwards still just returns its row.
  def test_collect_rejects_nesting_and_resets
    raised = false
    begin
      Snails::RouteTable.collect do
        Snails::RouteTable.collect {}
      end
    rescue ArgumentError
      raised = true
    end
    assert_equal true, raised
    row = Snails::RouteTable.get("/x", ApplicationController)
    assert_equal "/x", row.pattern
    assert_equal :index, row.action
  end
end

FixtureRunner.run(RouteDslTest, [
  "test_get_defaults_to_index",
  "test_post_defaults_to_create",
  "test_put_defaults_to_update",
  "test_delete_defaults_to_destroy",
  "test_explicit_action_overrides_default",
  "test_route_row_stores_the_controller_class",
  "test_helper_rows_carry_no_format",
  "test_helper_forwards_a_path_constraint",
  "test_helper_forwards_an_as_name",
  "test_helper_rows_have_no_name",
  "test_route_rejects_a_non_symbol_as_name",
  "test_helper_rows_carry_no_constraints",
  "test_fixture_table_row_is_built_by_the_helper",
  "test_fixture_bare_resources_flattens_in_order",
  "test_collect_rejects_nesting_and_resets"
])
