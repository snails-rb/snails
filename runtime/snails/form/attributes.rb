# A form declares each input attribute with `attribute :name, :type`. The
# declaration also gives the type check the input type for that attribute.
module Snails
  class Form
    # The attribute declarations for every form, as
    # [form class name, attribute name, type], in declaration order. A list
    # instead of a class instance variable: spinel does not copy a class
    # instance variable into a subclass, and the form class name in each entry
    # keeps subclasses from sharing declarations.
    ATTRIBUTES = []

    # The attribute types, and the phrase used in the type error message.
    TYPE_NAMES = {
      string: "String",
      integer: "Integer",
      float: "Float",
      time: "Time",
      hash: "Hash",
      array: "Array"
    }

    TYPE_PHRASES = {
      string: "a String",
      integer: "an Integer",
      float: "a Float",
      time: "a Time",
      hash: "a Hash",
      array: "an Array"
    }

    # Declare one attribute and its input type. Declare it before `validates`
    # uses it: `field_names` reads the declarations, so a rule declared before
    # its attribute cannot find the field.
    #
    # @param name [Symbol] the attribute name
    # @param type [Symbol] one of :string, :integer, :float, :time, :hash, :array
    # @return [void]
    # @raise [ArgumentError] a non-Symbol name, a non-Symbol or unknown type,
    #   or the same attribute declared twice — a rejected call adds nothing
    # @example
    #   attribute :title, :string
    #   attribute :count, :integer
    def self.attribute(name, type)
      raise ArgumentError, "attribute expects a Symbol name, got #{name.inspect}" unless name.is_a?(Symbol)
      raise ArgumentError, "attribute expects a Symbol type, got #{type.inspect}" unless type.is_a?(Symbol)
      unless TYPE_NAMES.key?(type)
        raise ArgumentError, "attribute :#{name} has unknown type :#{type} (known types: #{TYPE_NAMES.keys.join(", ")})"
      end
      ATTRIBUTES.each do |entry|
        if entry[0] == self.name && entry[1] == name
          raise ArgumentError, "attribute :#{name} is already declared for #{self.name}"
        end
      end
      ATTRIBUTES << [ self.name, name, type ]
    end

    # The type of each declared attribute, by attribute name. A form that
    # declares no attributes (a FIELDS-only form) returns an empty Hash.
    #
    # @return [Hash[Symbol, Symbol]] attribute name => type
    def self.field_types
      types = {}
      ATTRIBUTES.each do |entry|
        types[entry[1]] = entry[2] if entry[0] == self.name
      end
      types
    end

    private_constant :ATTRIBUTES, :TYPE_NAMES, :TYPE_PHRASES
  end
end
