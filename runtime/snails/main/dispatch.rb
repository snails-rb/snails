# request path — route table, controller params, and the API-only dispatch
# pipeline. Loaded by `runtime/snails/main.rb` before `main/server.rb`.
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

    # the request body's own params: urlencoded fields and multipart text
    # parts, nested by `ActionDispatch::ParamBuilder`, or a JSON object as its
    # structured hash with the JSON scalar types the client sent. Query and
    # path captures are not folded in; the dispatcher keeps this hash as
    # `request.request_parameters` and builds the merged params beside it.
    #
    # Multipart fields are flattened by name, so a repeated field keeps its last
    # value; urlencoded params keep every value, and a JSON body keeps its
    # arrays, nested objects, and scalar types.
    #
    # @param req [Tep::Request] the parsed request
    # @return [Hash{String => untyped}, nil] nil when the body is malformed
    #   (a body the runtime could not parse, a bad %-escape, invalid UTF-8,
    #   nesting too deep, or a name used as both an Array and a Hash); the
    #   dispatcher answers 400.
    def self.body_params(req)
      return nil if req.body_parse_failed?
      if req.form?
        return ActionDispatch::ParamBuilder.from_query_string(req.raw_body)
      end
      if req.multipart?
        keys = []
        values = []
        present = []
        req.body_fields.each do |k, v|
          keys.push(k)
          values.push(v)
          present.push(true)
        end
        return ActionDispatch::ParamBuilder.build(keys, values, present)
      end
      if req.json?
        return req.json_body
      end
      {}
    end

    # the controller's params: the body fields, the query string over them,
    # and the route's path captures over both. Body values keep the type the
    # body parser produced (JSON scalar values stay native); query and path
    # captures are Strings.
    #
    # The body hash is copied at the top level before the query is merged:
    # `request.request_parameters` keeps the same body hash, so merging into
    # it directly would make a query-only name appear in the body view.
    #
    # @param req [Tep::Request] the parsed request
    # @param path_params [Hash{String => String}] the router's captures
    # @param body [Hash{String => untyped}] the body-only params
    # @return [Hash{String => untyped}, nil] nil when the query string is
    #   malformed (a bad %-escape or invalid UTF-8); the dispatcher answers
    #   400.
    def self.request_params(req, path_params, body)
      query = ActionDispatch::ParamBuilder.from_query_string(req.raw_query)
      return nil if query.nil?
      out = {}
      body.each { |k, v| out[k] = v }
      query.each { |k, v| out[k] = v }
      path_params.each { |k, v| out[k] = v }
      out
    end

    # the default request pipeline called by `Tep::App#dispatch` for every
    # request: match, wire the typed request, run the controller, and copy
    # status/body/content-type back. API-only: `request_format` defaults to
    # JSON, and a route miss or malformed params returns the same JSON an app's
    # endpoints do; a controller's `Sqlx::RecordNotFound` becomes a JSON 404,
    # and a required parameter the client did not send becomes a JSON 400.
    #
    # A HEAD request matches the GET route it mirrors and reaches the action
    # as HEAD; the server sends that response's status and headers without
    # the message body.
    #
    # @param req [Tep::Request] the parsed request
    # @param res [Tep::Response] the response to fill
    # @return [void]
    def self.dispatch(req, res)
      # Under RH_SQL_TRACE each request line brackets its queries, so a trace
      # reader can attribute each SQL line to the request that ran it.
      if Sqlx::Database.sql_trace?
        $stderr.puts "-- " + req.verb + " " + req.path
      end

      request_path = req.path
      # HEAD is routed as the GET it mirrors — the same row, the same status
      # and headers. The request keeps its own verb, so `request.head?` and
      # the request log still say HEAD; only the route lookup changes.
      match_verb = req.verb == "HEAD" ? "GET" : req.verb
      matched = ActionDispatch::Router.match(match_verb, request_path, Snails::Main.route_table)
      if matched.nil?
        res.status = 404
        res.body = ActionController::JsonRender.encode({ "error" => "not_found" })
        res.headers["Content-Type"] = "application/json; charset=utf-8"
        return
      end
      Tep::Trace.apply_route(req, matched)
      body = Snails::Main.body_params(req)
      params = body.nil? ? nil : Snails::Main.request_params(req, matched.path_params, body)
      if params.nil?
        res.status = 400
        res.body = ActionController::JsonRender.encode({ "error" => "bad_request" })
        res.headers["Content-Type"] = "application/json; charset=utf-8"
        return
      end
      # One Parameters object shared by the controller and the request: the
      # strong-parameters reads must see the same tree from either handle.
      params = ActionController::Parameters.new(params)
      controller = matched.controller.new
      controller.params = params
      controller.path_parameters = matched.path_params
      # Wire the typed request actions read. Every parsed header is copied into
      # the request's internal env store, so `request.headers` reads the full
      # set and an absent header stays absent (nil, not an empty string).
      # `ActionController::Current` carries the same objects to code without the
      # controller instance; its action scope closes in the ensure below.
      user_agent = req.req_headers.fetch("user-agent", "")
      env = {}
      req.req_headers.each do |name, value|
        env[ActionDispatch::Http::Headers.env_key(name)] = value
      end
      request_obj = ActionDispatch::Request.new(env)
      request_obj.request_method = req.verb
      request_obj.path = request_path
      qm = req.raw_path.index("?")
      request_obj.query_string = req.raw_path[qm + 1, req.raw_path.length].to_s unless qm.nil?
      request_obj.remote_ip = ActionDispatch::RemoteIp.calculate(
        req.req_headers.fetch("x-forwarded-for", ""),
        req.remote_host,
        ActionDispatch::RemoteIp.trusted_proxies
      )
      request_obj.referer = req.req_headers.fetch("referer", "")
      request_obj.host = req.req_headers.fetch("host", "localhost")
      request_obj.body = req.raw_body
      request_obj.content_length = req.content_length
      # `params` is the merged view; `request_parameters` is the same body
      # fields without query or path. Both carry native JSON scalar values for
      # a JSON body and String values for a form body.
      request_obj.params = params
      request_obj.request_parameters = body
      request_obj.user_agent = user_agent
      request_obj.cookies = req.cookies
      response_format = matched.req_format.nil? ? :json : matched.req_format
      request_obj.format = response_format
      controller.request = request_obj
      controller.cookies = ActionController::CookieJar.new(request_obj.cookies)
      controller.request_format = response_format
      # The request line's matched fields. `Tep::App#dispatch` owns the
      # line itself (it also knows the duration), so this path reports
      # what it matched rather than writing a line per action.
      Snails::Logger::Context.controller = controller.class.name
      Snails::Logger::Context.action = matched.action.to_s
      Snails::Logger::Context.format = controller.request_format.to_s
      limited = ActionDispatch::RateLimit.dispatch_response(request_obj)
      unless limited.nil?
        res.status = limited[0]
        limited[1].each do |k, v|
          res.headers[k] = v
        end
        res.body = limited[2]
        return
      end
      begin
        ActionController::Current.request = request_obj
        ActionController::Current.controller = controller
        controller.process_action(matched.action)
      rescue Sqlx::RecordNotFound
        res.status = 404
        res.body = ActionController::JsonRender.encode({ "error" => "not_found" })
        res.headers["Content-Type"] = "application/json; charset=utf-8"
        return
      rescue Sqlx::CastError
        # A condition value that cannot be cast to the column type is a
        # malformed request, not a server failure — "1-welcome" on an integer
        # id answers 400 instead of reaching the driver as text or becoming a
        # 500. Apps rescue the same class to answer with their own body.
        res.status = 400
        res.body = ActionController::JsonRender.encode({ "error" => "bad_request" })
        res.headers["Content-Type"] = "application/json; charset=utf-8"
        return
      rescue ActionController::ParameterMissing
        # A required parameter the client did not send is the client's
        # error, not the server's — without this the exception reaches the
        # server as a 500. Apps rescue the same class to answer with their
        # own body; this is the default.
        res.status = 400
        res.body = ActionController::JsonRender.encode({ "error" => "bad_request" })
        res.headers["Content-Type"] = "application/json; charset=utf-8"
        return
      ensure
        ActionController::Current.request = nil
        ActionController::Current.controller = nil
      end

      res.status = controller.status
      res.body = controller.body
      res.headers["Location"] = controller.location unless controller.location.nil?
      # A render that named its own type carries it; the html default is left
      # to tep.
      if controller.content_type != "text/html; charset=utf-8"
        res.headers["Content-Type"] = controller.content_type
      end
      # Headers the action set besides `Location`. A nil value means the app
      # unset it, so it is not written.
      controller.headers.each do |k, v|
        res.headers[k] = v unless v.nil?
      end
      # Cookie writes the action or a filter recorded. Each pending entry is
      # one `Set-Cookie` line; the transport owns escaping and formatting.
      # `pending` is a spinel array of `Cookie` values; index and length are
      # the supported reads at this boundary.
      writes = controller.cookies.pending
      i = 0
      while i < writes.length
        cookie = writes[i]
        res.set_cookie(cookie.name, cookie.value, cookie.options)
        i += 1
      end
    end
  end
end
