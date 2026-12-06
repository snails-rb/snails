require_relative "test_helper"
require_relative "harness_runner"
require_relative "support/request"

# Path constraints on a route row — a constrained segment must match its
# regexp as a whole; a miss makes the row a non-match and the scan continues.
# The direct cases pin matching (anchoring, fallthrough, prefix captures,
# format stripping, validation); the dispatch case pins the 404-before-
# controller boundary on the fixture's constrained probe route.
class RouterConstraintTest < TestBase
  include TestRequest

  def constrained_route(pattern, constraints, action = :show)
    ActionDispatch::Router::Route.new("GET", pattern, HarnessConstraintProbeController, action, nil, constraints: constraints)
  end

  # A constraint matches the whole segment: a prefix or suffix beyond the
  # pattern is a miss, not a partial capture.
  def test_constraint_matches_the_whole_segment
    table = [constrained_route("/conversations/:id", { id: /c_[0-9a-f]{8,32}/ })]
    matched = ActionDispatch::Router.match("GET", "/conversations/c_1234abcd", table)
    assert_equal "c_1234abcd", matched.path_params["id"]
    assert_nil ActionDispatch::Router.match("GET", "/conversations/xxc_1234abcd", table)
    assert_nil ActionDispatch::Router.match("GET", "/conversations/c_1234abcdx", table)
    assert_nil ActionDispatch::Router.match("GET", "/conversations/c_1234abc", table)
  end

  # A constraint failure is a non-match for that row only; a later row can
  # still match the same path.
  def test_constraint_failure_falls_through_to_a_later_row
    table = [
      constrained_route("/conversations/:id", { id: /c_[0-9a-f]{8,32}/ }),
      ActionDispatch::Router::Route.new("GET", "/conversations/new", HarnessConstraintProbeController, :new)
    ]
    matched = ActionDispatch::Router.match("GET", "/conversations/new", table)
    assert_equal "/conversations/new", matched.pattern
    assert_equal :new, matched.action
  end

  # A prefixed capture (`~:username`) is constrained on the captured value,
  # not on the literal prefix.
  def test_prefixed_capture_is_constrained
    table = [constrained_route("/users/~:username", { username: /[a-z]+/ })]
    matched = ActionDispatch::Router.match("GET", "/users/~alice", table)
    assert_equal "alice", matched.path_params["username"]
    assert_nil ActionDispatch::Router.match("GET", "/users/~Alice", table)
  end

  # The format extension is peeled before matching, so the constraint sees
  # the bare segment and the action still receives the format.
  def test_format_extension_is_peeled_before_the_constraint
    table = [constrained_route("/conversations/:id", { id: /c_[0-9a-f]{8,32}/ })]
    matched = ActionDispatch::Router.match("GET", "/conversations/c_1234abcd.json", table)
    assert_equal "c_1234abcd", matched.path_params["id"]
    assert_equal "json", matched.path_params["format"]
    assert_nil ActionDispatch::Router.match("GET", "/conversations/not-an-id.json", table)
  end

  # Every constrained segment on a row must match.
  def test_multiple_constraints_must_all_match
    constraints = { team_id: /\d+/, id: /\d+/ }
    table = [constrained_route("/teams/:team_id/members/:id", constraints)]
    assert_equal true, !ActionDispatch::Router.match("GET", "/teams/7/members/42", table).nil?
    assert_nil ActionDispatch::Router.match("GET", "/teams/x/members/42", table)
    assert_nil ActionDispatch::Router.match("GET", "/teams/7/members/x", table)
  end

  # A regexp flag survives the whole-segment anchoring; the row does not
  # silently compile the source without its flags.
  def test_constraint_keeps_regexp_flags
    table = [constrained_route("/codes/:code", { code: /[a-z]+/i })]
    matched = ActionDispatch::Router.match("GET", "/codes/ABC", table)
    assert_equal "ABC", matched.path_params["code"]
    assert_nil ActionDispatch::Router.match("GET", "/codes/123", table)
  end

  # The segment parser behind validation: prefixed captures count, globs do
  # not — a glob spans segments, so a per-segment constraint cannot apply.
  def test_path_param_names_reads_segment_parameters_only
    route_class = ActionDispatch::Router::Route
    assert_equal ["post_id", "id"], route_class.path_param_names("/posts/:post_id/comments/:id")
    assert_equal ["username"], route_class.path_param_names("/users/~:username")
    assert_equal [], route_class.path_param_names("/files/*path")
    assert_equal [], route_class.path_param_names("/up")
  end

  # A key that the pattern does not capture is a declaration typo, not a
  # request condition.
  def test_route_rejects_an_unknown_constraint_key
    begin
      constrained_route("/conversations/:id", { idd: /c_/ })
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError for an unknown constraint key"
  end

  # The declaration uses Symbol keys; a String key is refused rather than
  # normalized silently.
  def test_route_rejects_non_symbol_constraint_keys
    begin
      constrained_route("/conversations/:id", { "id" => /c_/ })
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError for a String constraint key"
  end

  # A constraint value is a Regexp; a String is not a pattern here.
  def test_route_rejects_non_regexp_constraint_values
    begin
      constrained_route("/conversations/:id", { id: "c_" })
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError for a String constraint value"
  end

  # Boundary anchors are refused: a constraint is anchored to the whole
  # segment, so `^`/`$`/`\A`/`\z` would add line semantics instead.
  def test_route_rejects_boundary_anchors
    patterns = [/\Ac_/, /c_\z/, /^c_/, /c_$/]
    patterns.each do |pattern|
      begin
        constrained_route("/conversations/:id", { id: pattern })
      rescue ArgumentError
        next
      end
      raise "expected ArgumentError for an anchored constraint"
    end
  end

  # A glob spans segments; a per-segment constraint on it is refused.
  def test_route_rejects_a_glob_constraint
    begin
      constrained_route("/files/*path", { path: /[a-z]+/ })
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError for a glob constraint"
  end

  # The router rejects a constrained request before the controller runs: the
  # probe route answers 200 only for a matching id, so the 404 on a miss
  # proves the action was never entered.
  def test_dispatch_answers_404_before_the_controller
    valid = Tep::Response.new
    Snails::Main.dispatch(build_request("GET", "/constraint-probe/c_1234abcd"), valid)
    assert_equal 200, valid.status
    assert_equal '{"id":"c_1234abcd"}', valid.body

    invalid = Tep::Response.new
    Snails::Main.dispatch(build_request("GET", "/constraint-probe/not-an-id"), invalid)
    assert_equal 404, invalid.status
    assert_equal '{"error":"not_found"}', invalid.body
  end

  # The new declaration and matching helpers are internal; an app reaches
  # them through `resources` and `Route.new`, not directly.
  def test_internal_helpers_are_private
    route = constrained_route("/conversations/:id", { id: /c_/ })
    begin
      route.build_constraints(nil)
      raise "expected Route#build_constraints to be private"
    rescue NoMethodError
    end
    begin
      Snails::RouteTable.check_constraints(nil, [], "resources")
      raise "expected RouteTable.check_constraints to be private"
    rescue NoMethodError
    end
    begin
      Snails::RouteTable.constraints_in_path(nil, "/x")
      raise "expected RouteTable.constraints_in_path to be private"
    rescue NoMethodError
    end
    begin
      ActionDispatch::Router.constraint_matches?({}, "id", "x")
      raise "expected Router.constraint_matches? to be private"
    rescue NoMethodError
      return
    end
  end
end

FixtureRunner.run(RouterConstraintTest, [
  "test_constraint_matches_the_whole_segment",
  "test_constraint_failure_falls_through_to_a_later_row",
  "test_prefixed_capture_is_constrained",
  "test_format_extension_is_peeled_before_the_constraint",
  "test_multiple_constraints_must_all_match",
  "test_constraint_keeps_regexp_flags",
  "test_path_param_names_reads_segment_parameters_only",
  "test_route_rejects_an_unknown_constraint_key",
  "test_route_rejects_non_symbol_constraint_keys",
  "test_route_rejects_non_regexp_constraint_values",
  "test_route_rejects_boundary_anchors",
  "test_route_rejects_a_glob_constraint",
  "test_dispatch_answers_404_before_the_controller",
  "test_internal_helpers_are_private"
])
