# The request-params object: a String-keyed Hash with the strong-parameters
# reads an action uses (`require`, `permit`, `expect`). String-only is the
# contract, matching the parser's tree — `params[:id]` is nil, and filters name
# their keys with Symbols because those are code, not request data.
#
# It is a Hash subclass so every existing Hash read (`[]`, `fetch`, `key?`,
# `each`) keeps working and a form accepts it as input. It carries no
# permitted/unpermitted flag: this runtime writes through explicit SQL, so
# Rails' mass-assignment guard has no consumer here.
module ActionController
  class Parameters < Hash
    # Copy the input into the String-keyed store. A Symbol key from a
    # hand-built hash is stored under its String spelling, so the String-only
    # read stays the single rule. Nested Hashes are wrapped when read.
    #
    # @param parameters [Hash] the request params, or a Filtered set
    # @return [void]
    # @example
    #   ActionController::Parameters.new("message" => "hi")
    def initialize(parameters = {})
      unless parameters.is_a?(Hash)
        raise ArgumentError, "Parameters.new expects a Hash, got #{parameters.class}"
      end
      super()
      parameters.each do |key, value|
        self[key.to_s] = value
      end
    end

    # the value under a String key, with a nested Hash wrapped as Parameters
    # so `params["user"].permit(:name)` reads naturally. A Symbol key is not a
    # reader here: request data is String-keyed.
    #
    # @param key [String] the request key
    # @return [untyped] the stored value, or nil when absent
    # @example
    #   params["user"]   # => #<ActionController::Parameters …>
    def [](key)
      value = super(key)
      if value.is_a?(Hash) && !value.is_a?(Parameters)
        nested = Parameters.new(value)
        self[key] = nested
        value = nested
      end
      value
    end

    # the value the request carried for `name`, or a 400 when it is absent or
    # blank. A non-empty nested Hash is a valid value here — `expect` is the
    # shape guard for a scalar read. The name may be a Symbol or String; the
    # value is the request's.
    #
    # @param name [String, Symbol] the required key
    # @return [untyped] the value the request carried
    # @raise [ActionController::ParameterMissing] the value is absent or blank
    # @example
    #   params.require(:message)   # => "hi"
    def require(name)
      unless name.is_a?(String) || name.is_a?(Symbol)
        raise ArgumentError, "require expects a String or Symbol, got #{name.class}"
      end
      key = name.to_s
      value = self[key]
      if value.blank?
        raise(ActionController::ParameterMissing.new(key))
      end
      value
    end

    # the strong-parameters filter over this request params tree. Filters are
    # the same specs `ActionController::Params.permit` takes — Symbols for
    # scalar keys, Hashes for nested shapes — and the result is another
    # Parameters with String keys at every level.
    #
    # @param filters [Array<Symbol, Hash>] the allowed keys and their shapes
    # @return [Parameters] the permitted set
    # @raise [ArgumentError] a filter has a shape the value layer rejects
    # @example
    #   params.permit(:title, :body)
    #   params.permit(:uuid, { device: [ :name ] })
    def permit(*filters)
      Parameters.new(ActionController::Params.permit(self, filters.flatten))
    end

    # require and permit in one call, the shape guard a scalar read needs. A
    # Symbol filter returns one value; a Hash filter returns the permitted
    # nested Parameters; several filters return an Array, in the order given.
    # A scalar filter whose value is a nested Hash or Array is filtered out and
    # then fails the required read, so a tampered shape answers 400 instead of
    # reaching the action as a Hash.
    #
    # @param filters [Array<Symbol, Hash>] the required keys and their shapes
    # @return [untyped] one value, or an Array for several filters
    # @raise [ActionController::ParameterMissing] a required key is absent,
    #   blank, or filtered out by its scalar shape
    # @example
    #   params.expect(:message)             # => "hi"
    #   params.expect(user: [ :name ])      # => #<ActionController::Parameters …>
    def expect(*filters)
      permitted = permit(*filters)
      keys = []
      filters.flatten.each do |filter|
        if filter.is_a?(Hash)
          filter.each_key { |name| keys << name }
        else
          keys << filter
        end
      end
      values = keys.map { |key| permitted.require(key) }
      values.length == 1 ? values[0] : values
    end
  end
end
