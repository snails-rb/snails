# One-way normalization for model attribute keys. Request data is String-keyed
# and model attributes are Symbol-keyed; this module is the boundary that turns
# the former into the latter without making either side accept both.
module Sqlx
  module Attributes
    # Copies an attribute Hash into a Symbol-keyed Hash. String keys are
    # converted; nested values are left untouched. When the same key appears as
    # both a String and a Symbol, the later entry wins, matching Hash iteration
    # order.
    #
    # @param attrs [Hash{String, Symbol => untyped}] the attribute keys to normalize
    # @return [Hash{Symbol => untyped}] the Symbol-keyed copy
    # @raise [ArgumentError] attrs is not a Hash, or a key is neither a String
    #   nor a Symbol
    # @example
    #   Sqlx::Attributes.normalize({ "uuid" => "u", :host_info => {} })
    #   # => { uuid: "u", host_info: {} }
    def self.normalize(attrs)
      unless attrs.is_a?(Hash)
        raise ArgumentError, "attributes must be a Hash, got #{attrs.class}"
      end

      out = {}
      attrs.each do |key, value|
        unless key.is_a?(String) || key.is_a?(Symbol)
          raise ArgumentError, "attribute keys must be Strings or Symbols, got #{key.class}"
        end
        out[key.to_sym] = value
      end
      out
    end
  end
end
