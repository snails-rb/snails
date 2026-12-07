# A form declares each input attribute with `attribute :name, :type`. The
# declaration also gives the type check the input type for that attribute.
module Snails
  class Form
    # The attribute declarations for every form, as
    # [form class name, attribute name, type], in declaration order. A list
    # instead of a class instance variable: Ruby does not copy a class
    # instance variable into a subclass. The form class name in each entry
    # records the declaring class; lookups collect entries along the
    # ancestor chain, so a base form's fields are inherited.
    ATTRIBUTES = []

    # Field names that would shadow the whole-form Hash. A generated reader
    # named `to_h` would replace it. `attributes` is not a Form method, so a
    # form may declare it as a field.
    RESERVED_FIELD_NAMES = %w[to_h]

    # The attribute types, and the phrase used in the type error message.
    TYPE_NAMES = {
      string: "String",
      integer: "Integer",
      float: "Float",
      time: "Time",
      hash: "Hash",
      array: "Array",
      boolean: "Boolean"
    }

    TYPE_PHRASES = {
      string: "a String",
      integer: "an Integer",
      float: "a Float",
      time: "a Time",
      hash: "a Hash",
      array: "an Array",
      boolean: "a Boolean"
    }

    # Declare one attribute and its input type. Declare it before `validates`
    # uses it: `field_names` reads the declarations, so a rule declared before
    # its attribute cannot find the field. A generated reader named `to_h` is
    # rejected because it would replace the whole-form Hash; `attributes` is
    # not a Form method, so it is a normal field name. Redeclaring an
    # ancestor's field in a subclass overrides its type and default; the
    # same field declared twice for one form is rejected.
    #
    # `default:` fills the field when the input leaves it nil (an absent key, a
    # JSON null, or a blank String for a non-String type). The default must
    # already be the declared type — it is a declaration, not input, so it is
    # not cast — and must not be nil, so a field with a default is never nil
    # after `new`.
    #
    # @param name [Symbol] the attribute name
    # @param type [Symbol] one of :string, :integer, :float, :time, :hash,
    #   :array, :boolean
    # @return [void]
    # @raise [ArgumentError] a reserved name (`to_h`), a non-Symbol name, a
    #   non-Symbol or unknown type, an unknown option, a nil default, a
    #   default that is not the declared type, or the same attribute declared
    #   twice for the same form — a rejected call adds nothing
    # @example
    #   attribute :title, :string
    #   attribute :count, :integer
    #   attribute :limit, :integer, default: 50
    def self.attribute(name, type, **options)
      raise ArgumentError, "attribute expects a Symbol name, got #{name.inspect}" unless name.is_a?(Symbol)
      if RESERVED_FIELD_NAMES.include?(name.to_s)
        raise ArgumentError, "attribute :#{name} is reserved by Snails::Form; choose another field name"
      end
      raise ArgumentError, "attribute expects a Symbol type, got #{type.inspect}" unless type.is_a?(Symbol)
      unless TYPE_NAMES.key?(type)
        raise ArgumentError, "attribute :#{name} has unknown type :#{type} (known types: #{TYPE_NAMES.keys.join(", ")})"
      end
      has_default = false
      default = nil
      options.each do |key, value|
        unless key == :default
          raise ArgumentError, "attribute :#{name} has no option :#{key} (allowed: default)"
        end
        if value.nil?
          raise ArgumentError, "attribute :#{name} default must not be nil (omit default: instead)"
        end
        has_default = true
        default = value
      end
      if has_default && !default_matches_type?(type, default)
        raise ArgumentError, "attribute :#{name} default #{default.inspect} is not #{TYPE_PHRASES[type]} for type :#{type}"
      end
      ATTRIBUTES.each do |entry|
        if entry[0] == self.name && entry[1] == name
          raise ArgumentError, "attribute :#{name} is already declared for #{self.name}"
        end
      end
      ATTRIBUTES << [ self.name, name, type, default, has_default ]
    end

    # The type of each declared attribute, by attribute name, inherited
    # from ancestors. A subclass redeclaration of an ancestor's field
    # overrides its type. A form that declares no attributes in its chain
    # returns an empty Hash.
    #
    # @return [Hash[Symbol, Symbol]] attribute name => type
    def self.field_types
      types = {}
      chain = ancestors.map { |klass| klass.name }.reverse
      chain.each do |owner|
        ATTRIBUTES.each do |entry|
          types[entry[1]] = entry[2] if entry[0] == owner
        end
      end
      types
    end

    # The declared defaults, by attribute name, inherited from ancestors,
    # for the instance to fill in when the input leaves a field nil. A
    # subclass redeclaration replaces the ancestor's default wholesale:
    # without `default:` it removes it. A form without defaults returns an
    # empty Hash.
    #
    # @return [Hash[Symbol, untyped]] attribute name => default value
    def self.field_defaults
      defaults = {}
      chain = ancestors.map { |klass| klass.name }.reverse
      chain.each do |owner|
        ATTRIBUTES.each do |entry|
          next unless entry[0] == owner
          if entry[4]
            defaults[entry[1]] = entry[3]
          else
            defaults.delete(entry[1])
          end
        end
      end
      defaults
    end

    # Whether a declared default already has the attribute's type. The default
    # is not cast, so a wrong declaration fails at load instead of surfacing a
    # mistyped field later.
    def self.default_matches_type?(type, value)
      if type == :string
        value.is_a?(String)
      elsif type == :integer
        value.is_a?(Integer)
      elsif type == :float
        value.is_a?(Float)
      elsif type == :time
        value.is_a?(Time)
      elsif type == :hash
        value.is_a?(Hash)
      elsif type == :array
        value.is_a?(Array)
      elsif type == :boolean
        value == true || value == false
      else
        false
      end
    end

    private_constant :ATTRIBUTES, :RESERVED_FIELD_NAMES, :TYPE_NAMES, :TYPE_PHRASES

    # The declaration check serves `attribute`; an app never calls it.
    private_class_method :default_matches_type?
  end
end
