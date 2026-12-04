# Path router: matches (method, path) against the route table and resolves to
# (controller, action, path params). Path captures are `Hash[String, String]`
# because URL segments are always strings.

module ActionDispatch
  module Router
    # One entry in the route table.
    class Route
      attr_reader :verb, :pattern, :controller, :action, :req_format, :int_params,
                  :pattern_parts

      # `req_format` is the route-forced response format, nil when the path
      # decides. `int_params` is a space-joined list of digit-constrained params,
      # empty when none are constrained; a non-digit segment does not match.
      #
      # @param verb [String] the HTTP verb ("GET", "POST", ...)
      # @param pattern [String] the path pattern, e.g. "/devices/:id"
      # @param controller [Class] the controller class dispatched to
      # @param action [Symbol] the action dispatched
      # @param req_format [Symbol, nil] route-forced response format
      # @param int_params [String] space-joined digit-constrained param names
      def initialize(verb, pattern, controller, action, req_format = nil, int_params = +"")
        @verb        = verb.freeze
        @pattern     = pattern.freeze
        @controller  = controller
        @action      = action
        @req_format  = req_format
        @int_params  = int_params.freeze
        @pattern_parts = pattern.split("/").freeze
      end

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
          params = match_parts(route.pattern_parts, path_parts, route.int_params, format)
          unless params.nil?
            return ActionDispatch::Router::MatchResult.new(route.controller, route.action, route.pattern, params, route.req_format)
          end
        end
        i += 1
      end
      nil
    end

    # Match a path against a pattern containing `:name` segments; captures are
    # always string-to-string. A constrained non-digit segment is a non-match.
    def self.match_pattern(pattern, path, int_params = +"")
      match_parts(pattern.split("/"), path.split("/"), int_params)
    end

    # The segment loop over already-split parts. A `*name` glob must be last and
    # takes every remaining segment; every other route needs an exact count.
    def self.match_parts(pattern_parts, path_parts, int_params = +"", format = +"")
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
          if has_integer_constraint?(int_params, name) && !digits_only?(seg)
            return nil
          end
          params[name] = ap
        elsif pp != ap
          # A literal prefix before `:name` in one segment (`/~:username`) binds
          # the rest of the segment to the param.
          return nil unless pp.include?(":")
          plen = param_prefix_length(pp)
          return nil if plen <= 0 || ap.length <= plen
          return nil unless ap.start_with?(pp[0, plen].to_s)
          params[pp[plen + 1, pp.length].to_s] = ap[plen, ap.length].to_s
        end
        i += 1
      end
      params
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

    # Is `name` one of the route's digit-constrained params? `int_params` is the
    # space-joined constraint list carried on `Route`; the empty string means
    # the route constrains nothing.
    def self.has_integer_constraint?(int_params, name)
      return false if int_params.empty?
      parts = int_params.split(" ")
      i = 0
      while i < parts.length
        return true if parts[i] == name
        i += 1
      end
      false
    end

    # Constrained segments accept leading zeros (`/articles/007` is a match).
    def self.digits_only?(s)
      return false if s.empty?
      i = 0
      while i < s.length
        c = s[i, 1].to_s
        if c != "0" && c != "1" && c != "2" && c != "3" && c != "4" &&
           c != "5" && c != "6" && c != "7" && c != "8" && c != "9"
          return false
        end
        i += 1
      end
      true
    end

    # Private on purpose: `match` is the entry; these helpers are free to
    # change without notice.
    private_class_method :format_extension, :match_path, :match_pattern, :match_parts
    private_class_method :glob_rest, :param_prefix_length, :has_integer_constraint?, :digits_only?
  end
end
