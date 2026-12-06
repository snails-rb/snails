# Path router: matches (method, path) against the route table and resolves to
# (controller, action, path params). Path captures are `Hash[String, String]`
# because URL segments are always strings. A path constraint checks a captured
# segment's format; a segment that does not match makes the row a non-match,
# so a later row can still match.

module ActionDispatch
  module Router
    # One entry in the route table.
    class Route
      attr_reader :verb, :pattern, :controller, :action, :name, :req_format,
                  :constraints, :pattern_parts

      # A constraint must match a whole segment. Rails rejects boundary
      # anchors because the segment itself is the unit of match; `^`/`$` left
      # in a constraint would apply line semantics instead.
      ANCHOR_CHARACTERS = /\A(\\A|\^)|(\\Z|\\z|\$)\Z/
      private_constant :ANCHOR_CHARACTERS

      # `name` is the declared helper name from the route DSL's `as:`, or nil
      # when the row omits it. It is metadata: the generator derives the exact
      # collection/member helper names, and the router never uses this for
      # matching or path construction. `req_format` is the route-forced
      # response format, nil when the path decides. `constraints` maps path
      # parameter names to regexps; a constrained segment that does not match
      # makes the row a non-match. Keys are Symbols at the declaration boundary
      # and Strings on the row, because path params are String-keyed.
      #
      # @param verb [String] the HTTP verb ("GET", "POST", ...)
      # @param pattern [String] the path pattern, e.g. "/devices/:id"
      # @param controller [Class] the controller class dispatched to
      # @param action [Symbol] the action dispatched
      # @param req_format [Symbol, nil] route-forced response format
      # @param constraints [Hash{Symbol => Regexp}, nil] segment constraints
      # @param as [Symbol, nil] the declared helper name metadata
      # @raise [ArgumentError] a key is not a `:name` segment of the pattern,
      #   a value is not a Regexp, a pattern uses a boundary anchor, or `as`
      #   is not a Symbol
      # @example
      #   Route.new("GET", "/conversations/:id", ChatController, :show,
      #     constraints: { id: /c_[0-9a-f]{8,32}/ }, as: :conversation)
      def initialize(verb, pattern, controller, action, req_format = nil, constraints: nil, as: nil)
        @verb        = verb.freeze
        @pattern     = pattern.freeze
        @controller  = controller
        @action      = action
        @req_format  = req_format
        if !as.nil? && !as.is_a?(Symbol)
          raise ArgumentError, "Route: as must be a Symbol"
        end
        @name        = as
        @pattern_parts = pattern.split("/").freeze
        @constraints = build_constraints(constraints)
      end

      # The `:name` parameters a pattern captures. A glob (`*name`) is not a
      # segment parameter: it spans segments, so a per-segment constraint
      # cannot apply to it. A prefixed segment (`~:username`) contributes the
      # part after the colon, the same value the router captures.
      #
      # @param pattern [String] the path pattern
      # @return [Array<String>] the captured segment names, in pattern order
      # @api internal
      def self.path_param_names(pattern)
        names = []
        parts = pattern.split("/")
        i = 0
        while i < parts.length
          part = parts[i]
          if part.start_with?(":")
            name = part[1..]
            names << name unless name.empty?
          elsif !part.start_with?("*") && part.include?(":")
            j = 0
            while j < part.length
              if part[j, 1].to_s == ":"
                name = part[j + 1, part.length].to_s
                names << name unless name.empty?
                break
              end
              j += 1
            end
          end
          i += 1
        end
        names
      end

      # Each pattern is anchored once here, at table construction, so the
      # request path pays one `match?` per constrained segment. `to_s` carries
      # the regexp's own flags; the native target has no `Regexp#options`.
      # The declaration accepts Symbols; the row stores Strings to match the
      # path-param keys.
      def build_constraints(constraints)
        normalized = {}
        if !constraints.nil?
          if !constraints.is_a?(Hash)
            raise ArgumentError, "Route: constraints must be a Hash"
          end
          names = Route.path_param_names(@pattern)
          constraints.each do |name, pattern|
            if !name.is_a?(Symbol)
              raise ArgumentError, "Route: constraint keys must be Symbols"
            end
            if !pattern.is_a?(Regexp)
              raise ArgumentError, "Route: constraint #{name.inspect} must be a Regexp"
            end
            unless names.include?(name.to_s)
              raise ArgumentError, "Route: constraint #{name.inspect} is not a segment parameter of #{@pattern}"
            end
            if ANCHOR_CHARACTERS.match?(pattern.source)
              raise ArgumentError, "Route: constraint #{name.inspect} must not use a pattern boundary anchor — a constraint matches the whole segment"
            end
            normalized[name.to_s] = Regexp.new("\\A(?:" + pattern.to_s + ")\\z")
          end
        end
        normalized.freeze
      end
      private :build_constraints

    end

    # The result of a successful `Router.match` call: the resolved controller
    # class, action symbol, matched route pattern, and captured path parameters.
    class MatchResult
      attr_reader :controller, :action, :pattern, :path_params, :req_format

      def initialize(controller, action, pattern, path_params, req_format = nil)
        @controller  = controller
        @action      = action
        @pattern     = pattern
        @path_params = path_params
        @req_format  = req_format
      end
    end

    # The first row whose verb and pattern match the request.
    #
    # A registered extension on the last segment (`/posts.json`) is peeled
    # before matching, so a dynamic `:id` does not swallow it; the literal path
    # is the fallback for routes that genuinely contain a dot.
    #
    # @param method [String] the request verb
    # @param path [String] the request path
    # @param table [Array] the route table (`Snails::Main.route_table`)
    # @return [MatchResult, nil] the match, or nil when no row matches
    def self.match(method, path, table)
      dotted = path.split(".")
      if dotted.length >= 2
        ext = dotted[dotted.length - 1]
        if !ext.include?("/") && format_extension(ext)
          stripped = match_path(method, path[0, path.length - ext.length - 1].to_s, table, ext)
          return stripped unless stripped.nil?
        end
      end
      match_path(method, path, table, +"")
    end

    # Registered format extensions; an unlisted extension stays part of the path.
    def self.format_extension(ext)
      known = "html text js css ics csv vcf vtt png jpeg jpg gif bmp tiff svg webp mpeg mp3 mp4 ogg webm otf ttf woff woff2 pdf zip gzip xml rss atom yaml json".split(" ")
      i = 0
      while i < known.length
        return true if known[i] == ext
        i += 1
      end
      false
    end

    # One scan of the table for a path. `format` is the extension the request
    # carried; it reaches the action as `params["format"]`.
    def self.match_path(method, path, table, format)
      method_upcase = method.to_s.upcase
      path_parts = path.split("/")
      i = 0
      while i < table.length
        route = table[i]
        if route.verb.to_s == method_upcase
          params = match_parts(route.pattern_parts, path_parts, route.constraints, format)
          unless params.nil?
            return ActionDispatch::Router::MatchResult.new(route.controller, route.action, route.pattern, params, route.req_format)
          end
        end
        i += 1
      end
      nil
    end

    # The segment loop over already-split parts. A `*name` glob must be last and
    # takes every remaining segment; every other route needs an exact count. A
    # constrained segment must match its regexp as a whole; a mismatch makes
    # this row a non-match, not the request.
    def self.match_parts(pattern_parts, path_parts, constraints = {}, format = +"")
      last = pattern_parts.length - 1
      globbed = false
      if last >= 0
        tail = pattern_parts[last]
        globbed = tail.start_with?("*")
      end
      if globbed
        return nil if path_parts.length < pattern_parts.length
      elsif pattern_parts.length != path_parts.length
        return nil
      end
      params = {}
      params["format"] = format unless format.empty?
      i = 0
      while i < pattern_parts.length
        pp = pattern_parts[i]
        ap = path_parts[i]
        if pp.start_with?("*")
          params[pp[1..]] = glob_rest(path_parts, i)
        elsif pp.start_with?(":")
          name = pp[1..]
          seg = ap.to_s
          return nil unless constraint_matches?(constraints, name, seg)
          params[name] = ap
        elsif pp != ap
          # A literal prefix before `:name` in one segment (`/~:username`) binds
          # the rest of the segment to the param.
          return nil unless pp.include?(":")
          plen = param_prefix_length(pp)
          return nil if plen <= 0 || ap.length <= plen
          return nil unless ap.start_with?(pp[0, plen].to_s)
          name = pp[plen + 1, pp.length].to_s
          value = ap[plen, ap.length].to_s
          return nil unless constraint_matches?(constraints, name, value)
          params[name] = value
        end
        i += 1
      end
      params
    end

    # A constraint narrows a row, not the request: a segment that does not
    # match returns false and the table scan continues with the next row.
    def self.constraint_matches?(constraints, name, value)
      return true if constraints.empty?
      pattern = constraints[name]
      return true if pattern.nil?
      pattern.match?(value)
    end

    # The path from segment `from` on, slash-joined: a `*glob`'s value.
    def self.glob_rest(path_parts, from)
      rest = []
      j = from
      while j < path_parts.length
        seg = path_parts[j]
        rest << seg
        j += 1
      end
      rest.join("/")
    end

    # Where the `:` of a prefixed param segment (`~:username`) sits:
    # the prefix length, -1 when the segment has none.
    def self.param_prefix_length(segment)
      i = 0
      while i < segment.length
        return i if segment[i, 1].to_s == ":"
        i += 1
      end
      -1
    end

    # Private on purpose: `match` is the entry; these helpers are free to
    # change without notice.
    private_class_method :format_extension, :match_path, :match_parts, :constraint_matches?
    private_class_method :glob_rest, :param_prefix_length
  end
end
