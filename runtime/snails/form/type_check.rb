# Checks a form's input values against the declared attribute types before
# `normalize`. A nil value, or a blank String for a non-String type, is treated
# as missing input; a declared default then fills it. A wrong-typed value is
# recorded as a type error and cleared to nil, so every generated reader keeps
# returning its declared type. An Integer attribute also accepts a strict
# decimal String and stores the Integer, and a Boolean attribute reads the wire
# spellings "true"/"false"/"1"/"0", so an HTTP form can accept params without a
# hand-written conversion.
module Snails
  class Form
    # Check each declared attribute's input value. A value that does not match
    # the declared type is recorded for `valid?`, cleared to nil, and the
    # attribute's validation rules are skipped; the type error is the only
    # message for that field. Clearing keeps the declared type true for the
    # generated reader's RBS seed, which spinel enforces at runtime, while
    # `normalize` and custom validators may still read the field safely.
    #
    # @return [void]
    def check_attribute_types
      types = self.class.field_types
      return if types.empty?
      self.class.field_names.each do |name|
        attribute = name.to_sym
        next unless types.key?(attribute)
        type = types[attribute]
        value = read_attribute(attribute)
        next if value.nil?
        # A blank String for a non-String type means the field was left empty.
        if type != :string && value.is_a?(String) && value.blank?
          write_attribute(attribute, nil)
          next
        end
        if type == :string
          matched = value.is_a?(String)
        elsif type == :integer
          if value.is_a?(Integer)
            matched = true
          elsif value.is_a?(String) && value.match?(/\A-?[0-9]+\z/)
            write_attribute(attribute, value.to_i)
            matched = true
          else
            matched = false
          end
        elsif type == :float
          # The same numeric String forms numericality reads, so a value
          # accepted here is also a number to the rule.
          number = numerical_value(value)
          if number.nil?
            matched = false
          else
            write_attribute(attribute, number.to_f)
            matched = true
          end
        elsif type == :time
          matched = value.is_a?(Time)
        elsif type == :hash
          matched = value.is_a?(Hash)
        elsif type == :array
          matched = value.is_a?(Array)
        elsif type == :boolean
          if value == true || value == false
            matched = true
          elsif value == "true" || value == "1"
            write_attribute(attribute, true)
            matched = true
          elsif value == "false" || value == "0"
            write_attribute(attribute, false)
            matched = true
          else
            matched = false
          end
        else
          matched = false
        end
        next if matched
        @attribute_type_errors << [ attribute, type ]
        @failed_type_attributes << attribute
        write_attribute(attribute, nil)
      end
    end

    # Fill each declared default into a field the type phase left nil,
    # including a wrong-typed value the type check cleared. A default is a
    # declaration value, not input: `attribute` already checked it against the
    # type, so this does not cast it again. An input value that passed the type
    # check wins over the default.
    #
    # @return [void]
    def apply_defaults
      self.class.field_defaults.each do |name, default|
        write_attribute(name, default) if read_attribute(name).nil?
      end
    end

    # True when an attribute's input value has the declared type. A custom
    # `validate` method runs even when a field failed its type check, so a
    # cross-field rule reads this predicate before it compares fields and
    # leaves the type error as that field's only message.
    #
    # @param attribute [Symbol] the attribute name
    # @return [bool] true when the input passed the declared type check
    # @example
    #   validate :min_at_most_max
    #
    #   def min_at_most_max
    #     return unless input_type_valid?(:min) && input_type_valid?(:max)
    #     return if min.nil? || max.nil?
    #
    #     errors.add(:min, "must be less than or equal to max") if min > max
    #   end
    def input_type_valid?(attribute)
      !input_type_failed?(attribute)
    end

    # True when an attribute's input value failed the type check. Its
    # validation rules are skipped so the type error is the only message for
    # that field. `input_type_valid?` is the public reader custom rules use.
    #
    # @param attribute [Symbol] the attribute name
    # @return [bool]
    def input_type_failed?(attribute)
      @failed_type_attributes.include?(attribute)
    end

    # The phrase for the type error message, such as "a String" or
    # "an Integer".
    #
    # @param type [Symbol] a declared type
    # @return [String]
    def type_phrase(type)
      TYPE_PHRASES[type]
    end

    private :check_attribute_types, :apply_defaults, :input_type_failed?, :type_phrase
  end
end
