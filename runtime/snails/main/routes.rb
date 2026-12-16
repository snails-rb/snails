# Route identity — the composed route table and lookups by the controller
# identity request traces and logs carry. Loaded by `runtime/snails/main.rb`
# before `main/dispatch.rb`, and by `runtime/boot/worker.rb`: job code that
# names routes (internal-operation filters, trace policies) must resolve the
# same rows in a worker process that never dispatches a request.
module Snails
  module Main
    # the composed route table, built once on first use.
    #
    # The app's `config/routes.rb` declares `Snails::RouteTable.table`; it is
    # memoized because `Snails::RouteTable.table` constructs every Route on each
    # call. The table is frozen because an app reads the same rows dispatch
    # matches; neither side may rewrite the other's view.
    #
    # `resources` and `resource` return their rows as one Array, so an app
    # declares a bare expansion call in its table and this reader flattens
    # that one level — the splat form flattens to the same rows and stays
    # accepted. An element that is neither a Route nor an expansion row is
    # refused here, where the table is composed, not at match time.
    #
    # @return [Array<ActionDispatch::Router::Route>] the app's routes
    # @raise [ArgumentError] a table element is not a Route and not a row of a
    #   `resources`/`resource` expansion
    def self.route_table
      return @route_table unless @route_table.nil?
      rows = []
      Snails::RouteTable.table.each do |row|
        if row.is_a?(Array)
          row.each do |expanded_row|
            if !expanded_row.is_a?(ActionDispatch::Router::Route)
              raise ArgumentError, "route_table: a resources row must be a Route"
            end
            rows << expanded_row
          end
        elsif row.is_a?(ActionDispatch::Router::Route)
          rows << row
        else
          raise ArgumentError, "route_table: a table row must be a Route or a resources expansion"
        end
      end
      @route_table = rows.freeze
    end

    # the routes declared for one controller action, keyed by the identity
    # request traces and logs carry (`snails.controller`, `snails.action`).
    # One controller/action pair may sit on more than one row (GET and POST on
    # one path, or an alias), so every match is returned in table order.
    #
    # The names are keywords so a call states which identity each value is; two
    # positional strings could be swapped and silently return nothing.
    #
    # @param controller [String] the controller class name, e.g. "Api::PostsController"
    # @param action [String, Symbol] the action name, e.g. "show" or :show
    # @return [Array<ActionDispatch::Router::Route>] every matching row; empty when none
    # @raise [ArgumentError] the controller name is not a String, or the action is neither a String nor a Symbol
    # @example
    #   Snails::Main.routes_for(controller: "Api::PostsController", action: "show")
    def self.routes_for(controller:, action:)
      unless controller.is_a?(String)
        raise ArgumentError, "routes_for: controller must be a String"
      end
      unless action.is_a?(String) || action.is_a?(Symbol)
        raise ArgumentError, "routes_for: action must be a String or Symbol"
      end
      wanted_action = action.to_s
      rows = []
      Snails::Main.route_table.each do |route|
        next if route.controller.name != controller
        next if route.action.to_s != wanted_action
        rows << route
      end
      rows
    end
  end
end
