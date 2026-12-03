# Runs each validation rule on one attribute: read the value, apply the rule's
# conditions, and add the error. The methods stay private so `valid?` is the
# only entry point. A field that failed the type check skips its rules; the
# type error is the only message for that field.
module Snails
  class Form
    # run_rule — stop at a field whose input value failed the type check, then
    # apply the conditions (the condition methods, then `allow_nil`/
    # `allow_blank`), then run the rule. Values are read through
    # `read_attribute`, so no method is called by a runtime name. A rule-level
    # `message:` replaces the default message key (a declared option nothing
    # reads would be a silent failure). `elsif` keeps at most one error per
    # length violation, and the final `else` raises so a rule declared without
    # a matching branch cannot pass silently.
    def run_rule(attribute, rule, options)
      return if input_type_failed?(attribute)
      value = read_attribute(attribute)
      if options.is_a?(Hash)
        return if options.key?(:if) && !send(options[:if])
        return if options.key?(:unless) && send(options[:unless])
        return if options[:allow_nil] && value.nil?
        return if options[:allow_blank] && value.blank?
      end
      reported = options.is_a?(Hash) ? options[:message] : nil

      if rule == :presence
        @errors.add(attribute, reported || :blank) if value.blank?
      elsif rule == :length
        text_length = if value.is_a?(Array) || value.is_a?(Hash)
                        value.length
                      else
                        value.to_s.length
                      end
        exact = options[:is]
        if exact.is_a?(Integer)
          @errors.add(attribute, reported || :wrong_length, count: exact) if text_length != exact
        elsif options[:minimum].is_a?(Integer) && text_length < options[:minimum]
          @errors.add(attribute, reported || :too_short, count: options[:minimum])
        elsif options[:maximum].is_a?(Integer) && text_length > options[:maximum]
          @errors.add(attribute, reported || :too_long, count: options[:maximum])
        end
      elsif rule == :format
        if options[:without].is_a?(Regexp)
          @errors.add(attribute, reported || :invalid) if options[:without].match?(value.to_s)
        else
          @errors.add(attribute, reported || :invalid) unless options[:with].match?(value.to_s)
        end
      elsif rule == :inclusion
        unless member?(options[:in], value)
          @errors.add(attribute, reported || :inclusion, value: value)
        end
      elsif rule == :exclusion
        if member?(options[:in], value)
          @errors.add(attribute, reported || :exclusion, value: value)
        end
      elsif rule == :uniqueness
        column = options[:column] || attribute
        conditions = { column => value }
        scope = options[:scope]
        if scope.is_a?(Symbol)
          conditions[scope] = read_attribute(scope)
        elsif scope.is_a?(Array)
          scope.each do |name|
            conditions[name] = read_attribute(name)
          end
        end
        existing = options[:model].find_by(conditions)
        @errors.add(attribute, reported || :taken) unless existing.nil?
      elsif rule == :confirmation
        confirmed = read_attribute("#{attribute}_confirmation")
        if value.to_s != confirmed.to_s
          @errors.add("#{attribute}_confirmation".to_sym, reported || :confirmation, attribute: human_attribute_name(attribute))
        end
      elsif rule == :numericality
        run_numericality(attribute, value, options, reported)
      else
        raise "unhandled validation rule: #{rule}"
      end
    end

    # run_numericality — the value is a number and satisfies the declared
    # bounds. A typed `:integer` attribute has already rejected a non-integer
    # before this rule runs; `only_integer` also covers a form whose attribute
    # has no type check.
    # A decimal String is read as a number, but `only_integer` still requires
    # an Integer or an integer String. The first failing bound reports, in
    # the option order below.
    def run_numericality(attribute, value, options, reported)
      number = numerical_value(value)
      if number.nil?
        @errors.add(attribute, reported || :not_a_number)
        return
      end
      return unless options.is_a?(Hash)

      if options[:only_integer]
        integer_input = value.is_a?(Integer) ||
          (value.is_a?(String) && value.match?(/\A[+-]?[0-9]+\z/))
        unless integer_input
          @errors.add(attribute, reported || :not_an_integer)
          return
        end
        number = number.to_i if value.is_a?(String)
      end

      if options.key?(:greater_than) && !(number > options[:greater_than])
        @errors.add(attribute, reported || :greater_than, count: options[:greater_than])
        return
      end
      if options.key?(:greater_than_or_equal_to) && !(number >= options[:greater_than_or_equal_to])
        @errors.add(attribute, reported || :greater_than_or_equal_to, count: options[:greater_than_or_equal_to])
        return
      end
      if options.key?(:equal_to) && !(number == options[:equal_to])
        @errors.add(attribute, reported || :equal_to, count: options[:equal_to])
        return
      end
      if options.key?(:less_than) && !(number < options[:less_than])
        @errors.add(attribute, reported || :less_than, count: options[:less_than])
        return
      end
      if options.key?(:less_than_or_equal_to) && !(number <= options[:less_than_or_equal_to])
        @errors.add(attribute, reported || :less_than_or_equal_to, count: options[:less_than_or_equal_to])
        return
      end
      if options.key?(:other_than) && number == options[:other_than]
        @errors.add(attribute, reported || :other_than, count: options[:other_than])
        return
      end
    end

    # numerical_value — Integer and Float pass through; an integer String
    # becomes an Integer and a decimal String becomes a Float. Anything else
    # is not a number for this rule.
    def numerical_value(value)
      return value if value.is_a?(Integer) || value.is_a?(Float)
      return nil unless value.is_a?(String)
      return value.to_i if value.match?(/\A[+-]?[0-9]+\z/)
      return value.to_f if value.match?(/\A[+-]?[0-9]+(\.[0-9]+)?([eE][+-]?[0-9]+)?\z/)

      nil
    end

    # member? — the inclusion/exclusion membership test: an Array value
    # asks every element (the collection field contract), any other value
    # is one membership test on the delimiter. Membership is the
    # delimiter's own `include?`, with no type coercion.
    def member?(members, value)
      if value.is_a?(Array)
        value.all? { |item| members.include?(item) }
      else
        members.include?(value)
      end
    end

    private :run_rule, :run_numericality, :numerical_value, :member?
  end
end
