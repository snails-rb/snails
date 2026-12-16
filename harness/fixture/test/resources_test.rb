require_relative "test_helper"
require_relative "harness_runner"

# Snails::RouteTable.resources (core) — the five RESTful rows of a
# resource in declaration order (collection before member), the
# controller class carried on every row (and instantiable through it),
# the route-forced format when given, nil format when not, and the
# `only` filter (named actions kept, REST order regardless of list
# order, unknown name raises). Pure table construction; no server.
class ResourcesTest < TestBase
  def test_five_rows_in_rest_order
    rows = Snails::RouteTable.resources("/posts", ApplicationController)
    assert_equal 5, rows.length
    assert_equal ["GET", "POST", "GET", "PUT", "DELETE"], rows.map { |r| r.verb }
    assert_equal ["/posts", "/posts", "/posts/:id", "/posts/:id", "/posts/:id"], rows.map { |r| r.pattern }
    assert_equal [:index, :create, :show, :update, :destroy], rows.map { |r| r.action }
  end

  def test_every_route_row_includes_the_controller
    rows = Snails::RouteTable.resources("/posts", ApplicationController)
    rows.each do |r|
      assert_equal ApplicationController, r.controller
    end
  end

  # The carried value is the class itself: `matched.controller.new` is
  # the only instantiation path (no per-app symbol -> class case).
  def test_controller_class_instantiates
    rows = Snails::RouteTable.resources("/posts", ApplicationController)
    controller = rows[0].controller.new
    assert_equal ApplicationController, controller.class
  end

  def test_format_given_lands_on_every_row
    rows = Snails::RouteTable.resources("/posts", ApplicationController, :json)
    rows.each do |r|
      assert_equal :json, r.req_format
    end
  end

  def test_format_omitted_is_nil
    rows = Snails::RouteTable.resources("/posts", ApplicationController)
    rows.each do |r|
      assert_equal nil, r.req_format
    end
  end

  def test_nested_path_keeps_parent_segments
    rows = Snails::RouteTable.resources("/posts/:post_id/comments", ApplicationController)
    assert_equal "/posts/:post_id/comments", rows[0].pattern
    assert_equal "/posts/:post_id/comments/:id", rows[2].pattern
  end

  def test_only_keeps_named_actions
    rows = Snails::RouteTable.resources("/servers", ApplicationController, :json, [:index])
    assert_equal 1, rows.length
    assert_equal "GET", rows[0].verb
    assert_equal "/servers", rows[0].pattern
    assert_equal :index, rows[0].action
    assert_equal :json, rows[0].req_format
  end

  def test_only_keeps_rest_order_regardless_of_list_order
    rows = Snails::RouteTable.resources("/devices", ApplicationController, :json, [:show, :create])
    assert_equal 2, rows.length
    assert_equal ["POST", "GET"], rows.map { |r| r.verb }
    assert_equal ["/devices", "/devices/:id"], rows.map { |r| r.pattern }
    assert_equal [:create, :show], rows.map { |r| r.action }
  end

  # A constraint lands on the rows that capture the parameter: the collection
  # row keeps the parent constraint, and the member row keeps both.
  def test_constraints_land_on_rows_that_capture_the_parameter
    rows = Snails::RouteTable.resources("/posts/:post_id/comments", ApplicationController, :json, [:index, :show],
      constraints: { post_id: /\d+/, id: /\d+/ })
    assert_equal 2, rows.length
    assert_equal ["post_id"], rows[0].constraints.keys
    assert_equal ["post_id", "id"], rows[1].constraints.keys
  end

  # A member-only constraint with only: :index has no row to apply to, so the
  # declaration raises instead of silently doing nothing.
  def test_constraint_without_a_selected_row_raises
    begin
      Snails::RouteTable.resources("/posts", ApplicationController, :json, [:index], constraints: { id: /\d+/ })
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError for a constraint with no selected row"
  end

  # An unknown constraint name is a typo, not a request condition.
  def test_unknown_constraint_name_raises
    begin
      Snails::RouteTable.resources("/posts", ApplicationController, :json, nil, constraints: { idd: /\d+/ })
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError for an unknown constraint name"
  end

  # as: is the helper base; every row carries the declared name as metadata.
  def test_as_names_the_resource_base
    rows = Snails::RouteTable.resources("/posts", ApplicationController, :json, nil, as: :articles)
    rows.each do |row|
      assert_equal :articles, row.name
    end
  end

  def test_only_unknown_action_raises
    begin
      Snails::RouteTable.resources("/posts", ApplicationController, :json, [:indx])
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError from an unknown only action"
  end

  # The keyword forms land exactly like the positional ones: format on
  # every kept row, only keeping the named actions in REST order.
  def test_keywords_land_like_positional
    rows = Snails::RouteTable.resources("/devices", ApplicationController, format: :json, only: [:show, :create])
    assert_equal ["POST", "GET"], rows.map { |r| r.verb }
    rows.each do |r|
      assert_equal :json, r.req_format
    end
  end

  # Giving an option both positionally and by keyword is refused
  # instead of one silently winning.
  def test_positional_and_keyword_only_raises
    begin
      Snails::RouteTable.resources("/posts", ApplicationController, :json, [:index], only: [:show])
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError for positional and keyword only"
  end

  # The same refusal covers the format option.
  def test_positional_and_keyword_format_raises
    begin
      Snails::RouteTable.resources("/posts", ApplicationController, :json, nil, format: :json)
    rescue ArgumentError
      return
    end
    raise "expected ArgumentError for positional and keyword format"
  end
end

FixtureRunner.run(ResourcesTest, [
  "test_five_rows_in_rest_order",
  "test_every_route_row_includes_the_controller",
  "test_controller_class_instantiates",
  "test_format_given_lands_on_every_row",
  "test_format_omitted_is_nil",
  "test_nested_path_keeps_parent_segments",
  "test_only_keeps_named_actions",
  "test_only_keeps_rest_order_regardless_of_list_order",
  "test_constraints_land_on_rows_that_capture_the_parameter",
  "test_constraint_without_a_selected_row_raises",
  "test_unknown_constraint_name_raises",
  "test_as_names_the_resource_base",
  "test_only_unknown_action_raises",
  "test_keywords_land_like_positional",
  "test_positional_and_keyword_only_raises",
  "test_positional_and_keyword_format_raises"
])
