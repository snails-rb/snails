# The request-params object: a String-keyed Hash with the strong-parameters
# reads an action uses (`require`, `permit`, `expect`). Keys are Strings and
# values keep the type the request carried: JSON scalar values stay Integer,
# Float, true, false, or nil; form, query, and path values are Strings.
# `permit` keeps the scalar values Rails permits, and `require` accepts
# `false` as a present value.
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
    # reader here: request data is String-keyed. The value keeps its type.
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

    # the value the request carried for `name`, or a 400 when the key is absent
    # or the value is nil, a blank String, or an empty Hash/Array. `false` is a
    # present value, matching Rails; `0` and a non-empty nested Hash/Array are
    # present too.
    #
    # @param name [String, Symbol] the required key
    # @return [untyped] the value the request carried
    # @raise [ActionController::ParameterMissing] the key is absent or the value
    #   is nil, a blank String, or an empty Hash/Array
    # @example
    #   params.require(:message)   # => "hi"
    #   params.require(:enabled)   # => false
    def require(name)
      unless name.is_a?(String) || name.is_a?(Symbol)
        raise ArgumentError, "require expects a String or Symbol, got #{name.class}"
      end
      key = name.to_s
      value = self[key]
      if value.present? || value == false
        value
      else
        raise(ActionController::ParameterMissing.new(key))
      end
    end

    # the strong-parameters filter over this request params tree. Filters are
    # Symbols for scalar keys and Hashes for nested shapes. A Symbol filter
    # keeps any scalar value — nil, false, and numbers stay — and drops a
    # nested Hash or Array, matching Rails. `{}` keeps a nested Hash as-is; an
    # Array filter keeps only the listed keys of a Hash, or maps each Hash
    # element of an Array through the same list and passes non-Hash elements
    # through. A key absent from the request is not added, so an explicit nil
    # stays distinguishable from an absent key.
    #
    # @param filters [Array<Symbol, Hash>] the allowed keys and their shapes
    # @return [Parameters] the permitted set
    # @raise [ArgumentError] a filter has a shape the value layer rejects
    # @example
    #   params.permit(:enabled, :note)   # keeps false and nil
    #   params.permit(:uuid, { device: [ :name ] })
    def permit(*filters)
      result = {}
      filters.flatten.each do |filter|
        if filter.is_a?(Hash)
          filter.each do |name, spec|
            unless name.is_a?(Symbol)
              raise ArgumentError, "permit filter names must be Symbols, got #{name.inspect}"
            end

            unless spec == {} || spec.is_a?(Array)
              raise ArgumentError, "permit filter for #{name.inspect} must be {} or an Array, got #{spec.inspect}"
            end

            if spec.is_a?(Array)
              spec.each do |item|
                unless item.is_a?(Symbol)
                  raise ArgumentError, "permit list filters must be Symbols, got #{item.inspect}"
                end
              end
            end

            key = key_for(name)
            next if key.nil?

            filtered = filter_value(self[key], spec)
            result[name] = filtered unless filtered.nil?
          end
        elsif filter.is_a?(Symbol)
          key = key_for(filter)
          next if key.nil?
          value = self[key]
          next if value.is_a?(Hash) || value.is_a?(Array)
          result[filter] = value
        else
          raise ArgumentError, "permit filters must be Symbols or Hashes, got #{filter.inspect}"
        end
      end
      Parameters.new(result)
    end

    # require and permit in one call, the shape guard a scalar read needs. A
    # Symbol filter returns one value; a Hash filter returns the permitted
    # nested Parameters; several filters return an Array, in the order given.
    # A scalar filter whose value is a nested Hash or Array is filtered out and
    # then fails the required read, so a tampered shape answers 400 instead of
    # reaching the action as a Hash. A `false` value passes the required read.
    #
    # @param filters [Array<Symbol, Hash>] the required keys and their shapes
    # @return [untyped] one value, or an Array for several filters
    # @raise [ActionController::ParameterMissing] the required key is absent,
    #   its value is blank, or the scalar shape filters it out
    # @example
    #   params.expect(:message)             # => "hi"
    #   params.expect(:enabled)             # => false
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

    # The helpers below serve `permit` — an app never calls them.
    # Private on purpose: free to change or vanish without notice.
    #
    # `key_for`: the String key the params carry the name under; nil when it
    # is absent.
    def key_for(name)
      text = name.to_s
      return text if key?(text)
      nil
    end

    # `filter_value`: the value shaped by one filter spec — see `permit`.
    def filter_value(value, spec)
      if spec == {}
        return value if value.is_a?(Hash)
        nil
      elsif value.is_a?(Hash)
        names = []
        spec.each { |item| names << item.to_s }
        out = {}
        value.each do |key, nested|
          out[key] = nested if names.include?(key.to_s)
        end
        out
      elsif value.is_a?(Array)
        value.map { |element| element.is_a?(Hash) ? filter_value(element, spec) : element }
      end
    end

    private :key_for, :filter_value
  end
end
