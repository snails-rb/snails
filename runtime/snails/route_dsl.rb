# The route-declaration DSL behind every app's `config/routes.rb`: verb
# helpers, `resources`, and `resource`, with `RouteTable` reopened by the app.
#
# Helpers build `Route` rows without reading controller constants, so a row may
# name a class boot has not loaded; the table is built on the first dispatch.
# A `constraints:` hash declares segment formats on the row; the router owns
# matching and an invalid segment never reaches the controller.

module Snails
  module RouteTable
    # a GET row, defaulting to the collection action.
    #
    # @param path [String] the path pattern, e.g. "/servers"
    # @param controller [Class] the controller class the row dispatches to
    # @param action [Symbol] the action, when it breaks the convention (e.g. :show)
    # @param constraints [Hash{Symbol => Regexp}, nil] segment format constraints
    # @param as [Symbol, nil] the helper name for this row
    # @return [ActionDispatch::Router::Route] the constructed row
    # @raise [ArgumentError] a constraint key is not a segment parameter, a
    #   value is not a Regexp, a pattern uses a boundary anchor, or `as` is
    #   not a Symbol
    # @example
    #   get("/servers", Api::ServersController)
    #   get("/servers/:id", Api::ServersController, :show, as: :server)
    def self.get(path, controller, action = :index, constraints: nil, as: nil)
      row = ActionDispatch::Router::Route.new("GET", path, controller, action, constraints: constraints, as: as)
      @collecting << row unless @collecting.nil?
      row
    end

    # a POST row, defaulting to the creation action.
    #
    # @param path [String] the path pattern, e.g. "/login"
    # @param controller [Class] the controller class the row dispatches to
    # @param action [Symbol] the action, when it breaks the convention
    # @param constraints [Hash{Symbol => Regexp}, nil] segment format constraints
    # @param as [Symbol, nil] the helper name for this row
    # @return [ActionDispatch::Router::Route] the constructed row
    # @raise [ArgumentError] a constraint key is not a segment parameter, a
    #   value is not a Regexp, a pattern uses a boundary anchor, or `as` is
    #   not a Symbol
    # @example
    #   post("/login", Api::LoginController)
    def self.post(path, controller, action = :create, constraints: nil, as: nil)
      row = ActionDispatch::Router::Route.new("POST", path, controller, action, constraints: constraints, as: as)
      @collecting << row unless @collecting.nil?
      row
    end

    # a PUT row, defaulting to the update action.
    #
    # @param path [String] the path pattern, e.g. "/account/password"
    # @param controller [Class] the controller class the row dispatches to
    # @param action [Symbol] the action, when it breaks the convention
    # @param constraints [Hash{Symbol => Regexp}, nil] segment format constraints
    # @param as [Symbol, nil] the helper name for this row
    # @return [ActionDispatch::Router::Route] the constructed row
    # @raise [ArgumentError] a constraint key is not a segment parameter, a
    #   value is not a Regexp, a pattern uses a boundary anchor, or `as` is
    #   not a Symbol
    # @example
    #   put("/account/password", Api::PasswordsController)
    def self.put(path, controller, action = :update, constraints: nil, as: nil)
      row = ActionDispatch::Router::Route.new("PUT", path, controller, action, constraints: constraints, as: as)
      @collecting << row unless @collecting.nil?
      row
    end

    # a DELETE row, defaulting to the destruction action.
    #
    # @param path [String] the path pattern, e.g. "/me/account"
    # @param controller [Class] the controller class the row dispatches to
    # @param action [Symbol] the action, when it breaks the convention
    # @param constraints [Hash{Symbol => Regexp}, nil] segment format constraints
    # @param as [Symbol, nil] the helper name for this row
    # @return [ActionDispatch::Router::Route] the constructed row
    # @raise [ArgumentError] a constraint key is not a segment parameter, a
    #   value is not a Regexp, a pattern uses a boundary anchor, or `as` is
    #   not a Symbol
    # @example
    #   delete("/me/account", Api::Me::AccountController)
    def self.delete(path, controller, action = :destroy, constraints: nil, as: nil)
      row = ActionDispatch::Router::Route.new("DELETE", path, controller, action, constraints: constraints, as: as)
      @collecting << row unless @collecting.nil?
      row
    end

    # collect the rows declared in the block, in declaration order.
    # Inside the block the verb helpers and the expansions append their
    # rows instead of only returning them, so an app's table is a bare
    # sequence of declarations with no array literal to assemble. The
    # collection is reset even when the block raises, and a nested
    # `collect` is refused rather than overwriting the outer rows.
    #
    # @raise [ArgumentError] `collect` is already running
    # @return [Array<ActionDispatch::Router::Route>] the collected rows
    # @example
    #   def self.table
    #     collect do
    #       get("/up", Snails::HealthController, :show)
    #       resources("/posts", Api::PostsController, format: :json)
    #     end
    #   end
    def self.collect
      if !@collecting.nil?
        raise ArgumentError, "collect: already collecting routes"
      end
      @collecting = []
      rows = []
      begin
        yield
      ensure
        rows = @collecting
        @collecting = nil
      end
      rows
    end

    # the five RESTful rows of a resource as `Array[Route]`: index/create on the
    # collection path, show/update/destroy on `path/:id`, collection rows before
    # member rows. The app declares the bare call in its table; the table
    # reader flattens the expansion, so first-match order is preserved
    # exactly as declared.
    #
    # @param path [String] the collection path as written — a nested
    #   resource's parent segments are path text ("/posts/:post_id/
    #   comments"); member rows append "/:id"
    # @param controller [Class] the controller class every row
    #   dispatches to — `matched.controller.new`
    # @param positional_format [Symbol, nil] deprecated positional form of
    #   `format:`; passing it reports a deprecation
    # @param positional_only [Array[Symbol], nil] deprecated positional form
    #   of `only:`; passing it reports a deprecation
    # @param format [Symbol, nil] the route-forced format on every row
    #   (nil = infer from path)
    # @param only [Array[Symbol], nil] the actions to keep, e.g.
    #   `[:create, :show]` — nil keeps all five. Rows come out in REST
    #   order regardless of the order named
    # @param constraints [Hash{Symbol => Regexp}, nil] segment format
    #   constraints applied by parameter name; a key that no selected row
    #   captures raises because it would never apply
    # @param as [Symbol, nil] the helper name base; the generator derives the
    #   member by singularizing it; nil keeps the generator's derivation
    # @return [Array<ActionDispatch::Router::Route>] the selected rows
    # @raise [ArgumentError] `only` names something outside the five
    #   RESTful actions, `constraints` names a parameter the selected rows
    #   do not capture / is not a valid constraint, `as` is not a Symbol, or
    #   an option is given both positionally and by keyword
    # @example
    #   resources("/posts", Api::PostsController, format: :json)
    #   resources("/devices", Api::DevicesController, format: :json, only: [:create, :show])
    #   resources("/conversations", Api::ConversationsController, format: :json,
    #     constraints: { id: /c_[0-9a-f]{8,32}/ }, as: :conversations)
    def self.resources(path, controller, positional_format = nil, positional_only = nil, constraints: nil, as: nil, format: nil, only: nil)
      # RemovedInSnails18. Positional format/only resolve here until the
      # shim goes; the keyword forms are the surface from 1.7.0 on.
      if !positional_format.nil? && !format.nil?
        raise ArgumentError, "resources: give `format` by keyword or position, not both"
      end
      if !positional_only.nil? && !only.nil?
        raise ArgumentError, "resources: give `only` by keyword or position, not both"
      end
      effective_format = positional_format.nil? ? format : positional_format
      effective_only = positional_only.nil? ? only : positional_only
      if !positional_format.nil? || !positional_only.nil?
        Snails::Deprecation.warn("`resources` positional `format`/`only` arguments", removed_in: "1.8.0", replacement: "`format:`/`only:` keywords")
      end
      check_actions(effective_only, [:index, :create, :show, :update, :destroy], "resources")
      member_path = path + "/:id"
      on_index = action_selected?(effective_only, :index)
      on_create = action_selected?(effective_only, :create)
      on_show = action_selected?(effective_only, :show)
      on_update = action_selected?(effective_only, :update)
      on_destroy = action_selected?(effective_only, :destroy)
      paths = []
      paths << path if on_index || on_create
      paths << member_path if on_show || on_update || on_destroy
      check_constraints(constraints, paths, "resources")
      collection_constraints = constraints_in_path(constraints, path)
      member_constraints = constraints_in_path(constraints, member_path)
      rows = []
      rows << ActionDispatch::Router::Route.new("GET", path, controller, :index, effective_format, constraints: collection_constraints, as: as) if on_index
      rows << ActionDispatch::Router::Route.new("POST", path, controller, :create, effective_format, constraints: collection_constraints, as: as) if on_create
      rows << ActionDispatch::Router::Route.new("GET", member_path, controller, :show, effective_format, constraints: member_constraints, as: as) if on_show
      rows << ActionDispatch::Router::Route.new("PUT", member_path, controller, :update, effective_format, constraints: member_constraints, as: as) if on_update
      rows << ActionDispatch::Router::Route.new("DELETE", member_path, controller, :destroy, effective_format, constraints: member_constraints, as: as) if on_destroy
      rows.each do |row|
        @collecting << row unless @collecting.nil?
      end
      rows
    end

    # the four RESTful rows of a singular resource as `Array[Route]`: one path
    # with no `:id` segment, because the resource exists once per client. show
    # is the GET row, create POST, update PUT, destroy DELETE. The app
    # declares the bare call in its table; the table reader flattens the
    # expansion, so first-match order is preserved exactly as declared.
    #
    # @param path [String] the singular path as written — a nested resource's
    #   parent segments are path text ("/users/:user_id/profile")
    # @param controller [Class] the controller class every row dispatches to
    # @param positional_format [Symbol, nil] deprecated positional form of
    #   `format:`; passing it reports a deprecation
    # @param positional_only [Array[Symbol], nil] deprecated positional form
    #   of `only:`; passing it reports a deprecation
    # @param format [Symbol, nil] the route-forced format on every row
    #   (nil = infer from path)
    # @param only [Array[Symbol], nil] the actions to keep, e.g.
    #   `[:show, :create, :destroy]` — nil keeps all four. Rows come out in
    #   REST order regardless of the order named
    # @param constraints [Hash{Symbol => Regexp}, nil] segment format
    #   constraints applied by parameter name; a key that no selected row
    #   captures raises because it would never apply
    # @param as [Symbol, nil] the helper name; all four rows share it; nil
    #   keeps the generator's derivation
    # @return [Array<ActionDispatch::Router::Route>] the selected rows
    # @raise [ArgumentError] `only` names something outside the four singular
    #   actions, `constraints` names a parameter the selected rows do not
    #   capture / is not a valid constraint, `as` is not a Symbol, or an
    #   option is given both positionally and by keyword
    # @example
    #   resource("/profile", Api::ProfileController, format: :json)
    #   resource("/v1/session", Api::SessionsController, format: :json, only: [:show, :create, :destroy])
    def self.resource(path, controller, positional_format = nil, positional_only = nil, constraints: nil, as: nil, format: nil, only: nil)
      # RemovedInSnails18. Positional format/only resolve here until the
      # shim goes; the keyword forms are the surface from 1.7.0 on.
      if !positional_format.nil? && !format.nil?
        raise ArgumentError, "resource: give `format` by keyword or position, not both"
      end
      if !positional_only.nil? && !only.nil?
        raise ArgumentError, "resource: give `only` by keyword or position, not both"
      end
      effective_format = positional_format.nil? ? format : positional_format
      effective_only = positional_only.nil? ? only : positional_only
      if !positional_format.nil? || !positional_only.nil?
        Snails::Deprecation.warn("`resource` positional `format`/`only` arguments", removed_in: "1.8.0", replacement: "`format:`/`only:` keywords")
      end
      check_actions(effective_only, [:show, :create, :update, :destroy], "resource")
      on_show = action_selected?(effective_only, :show)
      on_create = action_selected?(effective_only, :create)
      on_update = action_selected?(effective_only, :update)
      on_destroy = action_selected?(effective_only, :destroy)
      paths = []
      paths << path if on_show || on_create || on_update || on_destroy
      check_constraints(constraints, paths, "resource")
      row_constraints = constraints_in_path(constraints, path)
      rows = []
      rows << ActionDispatch::Router::Route.new("GET", path, controller, :show, effective_format, constraints: row_constraints, as: as) if on_show
      rows << ActionDispatch::Router::Route.new("POST", path, controller, :create, effective_format, constraints: row_constraints, as: as) if on_create
      rows << ActionDispatch::Router::Route.new("PUT", path, controller, :update, effective_format, constraints: row_constraints, as: as) if on_update
      rows << ActionDispatch::Router::Route.new("DELETE", path, controller, :destroy, effective_format, constraints: row_constraints, as: as) if on_destroy
      rows.each do |row|
        @collecting << row unless @collecting.nil?
      end
      rows
    end

    # every name in `only` must be one of `allowed`. A typo there would
    # otherwise silently drop the row and the app would see a 404 where it
    # declared a route. It raises when the table is built, before a route can
    # 404. A nil list has no names to check.
    #
    # @param only [Array[Symbol], nil] the action subset the helper will keep
    # @param allowed [Array[Symbol]] the actions the helper can declare
    # @param helper [String] the declaration name used in the error
    # @raise [ArgumentError] `only` names an action outside `allowed`
    def self.check_actions(only, allowed, helper)
      return if only.nil?
      i = 0
      while i < only.length
        name = only[i]
        unless action_selected?(allowed, name)
          raise ArgumentError, "#{helper}: unknown action #{name}"
        end
        i += 1
      end
    end

    # is `name` one of the caller's `only` list? A nil list selects everything;
    # membership is a `==` scan.
    #
    # @param only [Array[Symbol], nil] the action subset `resources` will keep
    # @param name [Symbol] the action the row would declare
    # @return [Boolean] true when the row survives the subset
    def self.action_selected?(only, name)
      return true if only.nil?
      j = 0
      while j < only.length
        return true if only[j] == name
        j += 1
      end
      false
    end

    # Every constraint key must name a parameter of a row that will exist. A
    # key that only fits a filtered-out row would be dead configuration, so it
    # raises when the table is built instead of being silently ignored.
    #
    # @param constraints [Hash{Symbol => Regexp}, nil] the declaration
    # @param paths [Array<String>] the patterns the selected rows will use
    # @param helper [String] the declaration name used in the error
    # @raise [ArgumentError] `constraints` is not a Hash, or a key is not a
    #   segment parameter of any selected row
    def self.check_constraints(constraints, paths, helper)
      return if constraints.nil?
      if !constraints.is_a?(Hash)
        raise ArgumentError, "#{helper}: constraints must be a Hash"
      end
      names = []
      paths.each do |path|
        names.concat(ActionDispatch::Router::Route.path_param_names(path))
      end
      constraints.each_key do |name|
        unless names.include?(name.to_s)
          raise ArgumentError, "#{helper}: constraint #{name.inspect} is not a path parameter of the selected rows"
        end
      end
    end

    # The constraints for one row: a resource's collection row does not carry
    # the member `:id`, so keys outside that row's pattern are dropped. `Route`
    # rejects an unknown key on a hand row; this keeps the expansion rows exact.
    #
    # @param constraints [Hash{Symbol => Regexp}, nil] the declaration
    # @param path [String] the row's pattern
    # @return [Hash{Symbol => Regexp}, nil] the keys that row captures
    def self.constraints_in_path(constraints, path)
      return nil if constraints.nil?
      names = ActionDispatch::Router::Route.path_param_names(path)
      selected = {}
      constraints.each do |name, pattern|
        selected[name] = pattern if names.include?(name.to_s)
      end
      selected
    end

    # `check_actions` / `action_selected?` back `resources` and `resource` — an
    # app calls one of those, never these. Private on purpose: not supported
    # for app use, free to change or vanish without notice.
    private_class_method :check_actions, :action_selected?
    private_class_method :check_constraints, :constraints_in_path
  end
end
