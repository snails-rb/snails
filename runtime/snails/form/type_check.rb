# Checks a form's input values against the declared attribute types before
# `normalize`. A nil value, or a blank String for a non-String type, is treated
# as missing input. An Integer attribute also accepts a strict decimal String
# and stores the Integer, and a Float attribute accepts a Float, an Integer, or
# a numeric String and stores the Float, so an HTTP form can accept params
# without a hand-written conversion.
module Snails
  class Form
    # Check each declared attribute's input value. A value that does not match
    # the declared type is recorded for `valid?`, and the attribute's validation
    # rules are skipped; the type error is the only message for that field.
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
        else
          matched = false
        end
        next if matched
        @attribute_type_errors << [ attribute, type ]
        @failed_type_attributes << attribute
      end
    end

    # True when an attribute's input value failed the type check. Its
    # validation rules are skipped so the type error is the only message for
    # that field.
    #
    # @param attribute [Symbol] the attribute name
    # @return [bool]
    def attribute_type_failed?(attribute)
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

    private :check_attribute_types, :attribute_type_failed?, :type_phrase
  end
end
