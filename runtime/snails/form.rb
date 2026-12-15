# The form object: a list of declared attributes, ordered validation rules,
# and an ordered error list. It validates input and does not write to the
# database.
#
# Rules are stored in module-level arrays, not class instance variables,
# keyed by the declaring class name. Lookups walk the ancestor chain, so a
# subclass inherits its base form's fields and rules: a base form shares
# declarations as well as methods, ancestors first.
module Snails
  class Form
    # ---- declaration lists (module-level, keyed by declaring class) -----
    # Array constants, not class instance variables: Ruby does not copy a
    # class instance variable into a subclass. The form class name in each
    # entry records the declaring class; lookups collect entries along the
    # ancestor chain.

    VALIDATIONS = []
    MESSAGE_SCOPES = []

    # Options that may sit at the `validates` call level and apply to
    # every rule in that call — `validates :email, presence: true, if:
    # :ready?`. A rule-level option of the same name wins.
    DEFAULT_RULE_OPTIONS = [ :if, :unless, :allow_nil, :allow_blank ]

    # The names of the fields this form declares, from its `attribute`
    # declarations and its ancestors', ancestors first. They select input
    # keys and check `validates` and `errors.add` names. A subclass that
    # redeclares an ancestor's field overrides its type and default; the
    # field keeps the ancestor's position.
    #
    # @return [Array[String]] the names in declaration order — a copy, so a
    #   caller cannot change the declaration
    # @raise [ArgumentError] the form declares no attributes — a form without
    #   fields cannot select input or check rule names
    # @example
    #   attribute :email, :string
    #   attribute :password, :string
    def self.field_names
      names = []
      chain = ancestors.map { |klass| klass.name }.reverse
      chain.each do |owner|
        ATTRIBUTES.each do |entry|
          if entry[0] == owner
            field = entry[1].to_s
            names << field unless names.include?(field)
          end
        end
      end
      if names.empty?
        raise ArgumentError, "#{self.name} must declare attributes: attribute :name, :type"
      end
      names
    end

    # declare validation rules for the form's fields. Rules run in declaration
    # order during `valid?`, and the errors keep that order — an HTTP 422 body
    # is an ordered message list, so declaration order is the contract. One
    # call may name several fields; each rule's attributes are declared
    # together, before the next rule's (rule-major).
    #
    # Common options may sit at the call level and apply to every rule
    # in the call — `validates :email, presence: true, if: :ready?` —
    # or inside one rule's hash; a rule-level option wins.
    #
    # @param attributes [Array[Symbol]] field names from the form's attribute
    #   declarations
    # @param rules [Hash[Symbol, (true, Hash)]] rule name => `true` or
    #   an option hash — the common options (`message`, `allow_nil`,
    #   `allow_blank`, `if`, `unless`) plus the rule's own (see
    #   `RULE_DECLARATION_OPTIONS`). `if`/`unless`/`allow_nil`/
    #   `allow_blank` at the call level apply to every rule below them.
    # @return [void]
    # @raise [ArgumentError] a non-Symbol attribute, a name that is not
    #   a declared field, an unknown rule, options that do not satisfy
    #   the rule, or a confirmation field that is not declared — a
    #   rejected call registers nothing
    # @example
    #   attribute :email, :string
    #   attribute :password, :string
    #   attribute :password_confirmation, :string
    #   attribute :kind, :string
    #
    #   validates :email, presence: true, format: { with: /\A...\z/ }, allow_blank: true
    #   validates :kind, inclusion: { in: %w[counter delta gauge] }, allow_blank: true
    #   validates :password, presence: true
    #   validates :password, length: { minimum: 8, maximum: 128 }, allow_blank: true
    #   validates :password, confirmation: true, if: :password_length_ok?
    def self.validates(*attributes, **rules)
      raise ArgumentError, "validates expects at least one attribute" if attributes.empty?
      raise ArgumentError, "validates expects at least one rule" if rules.empty?
      fields = field_names
      attributes.each do |attribute|
        raise ArgumentError, "validates expects Symbol attributes, got #{attribute}" unless attribute.is_a?(Symbol)
        unless fields.include?(attribute.to_s)
          raise ArgumentError, "validates: :#{attribute} is not a field of #{self.name} (fields: #{fields.join(", ")})"
        end
      end
      defaults = {}
      rule_entries = []
      rules.each do |rule, options|
        if DEFAULT_RULE_OPTIONS.include?(rule)
          defaults[rule] = options
        else
          rule_entries << [ rule, options ]
        end
      end
      raise ArgumentError, "validates expects at least one rule" if rule_entries.empty?
      checked = []
      rule_entries.each do |rule, options|
        merged = merge_rule_options(options, defaults)
        checked << [ rule, check_rule_options(rule, merged) ]
      end
      checked.each do |rule, _options|
        next unless rule == :confirmation
        attributes.each do |attribute|
          confirmation_field = "#{attribute}_confirmation"
          unless fields.include?(confirmation_field)
            raise ArgumentError, "validates: confirmation on :#{attribute} needs the field :#{confirmation_field} (fields: #{fields.join(", ")})"
          end
        end
      end
      checked.each do |rule, options|
        attributes.each do |attribute|
          VALIDATIONS << [ self.name, :rule, attribute, rule, options ]
        end
      end
    end

    # declare an instance method as a custom validation. It runs in
    # declaration order like a rule and reports through `errors.add`, for
    # conditions the declarative rules do not express (short-circuits,
    # cross-field rules). `if:`/`unless:` guard the call with a Symbol method
    # name, as on a rule. The method is called with `send`, so a typo'd name
    # raises NoMethodError at the first `valid?` instead of skipping silently.
    #
    # @param method_names [Array[Symbol]] the method names
    # @param options [Hash] the `if:`/`unless:` Symbol guards
    # @return [void]
    # @raise [ArgumentError] a non-Symbol name or an unknown option
    # @example
    #   validate :email_is_blocked, if: :check_email?
    #
    #   def email_is_blocked
    #     errors.add(:email, "is blocked") if email == "blocked@x.test"
    #   end
    def self.validate(*method_names, **options)
      raise ArgumentError, "validate expects at least one method" if method_names.empty?
      options.keys.each do |key|
        next if key == :if || key == :unless
        raise ArgumentError, "validate has no option :#{key} (allowed: if, unless)"
      end
      check_guard_options(options, "validate")
      guards = {}
      options.each do |key, value|
        guards[key] = value
      end
      method_names.each do |method_name|
        raise ArgumentError, "validate expects Symbols, got #{method_name}" unless method_name.is_a?(Symbol)
        VALIDATIONS << [ self.name, :custom, method_name, nil, guards ]
      end
    end

    # point this form's error keys at a locale subtree. Without it, keys resolve
    # under `activemodel.errors.models.<form_name>.attributes`.
    #
    # @param scope [String] the locale subtree prefix
    # @return [void]
    # @raise [ArgumentError] a non-String scope
    # @example
    #   message_scope "activerecord.errors.models.user.attributes"
    def self.message_scope(scope)
      raise ArgumentError, "message_scope expects a String, got #{scope.inspect}" unless scope.is_a?(String)
      MESSAGE_SCOPES << [ self.name, scope ]
    end

    # Copy the input hash into the declared fields with `write_attribute`,
    # check the declared attribute types on the input values, fill declared
    # defaults into fields still nil, then run `normalize`. The type check runs
    # before `normalize` so a `normalize` method that changes a value's class
    # cannot hide the input's original type; a value that fails the type check
    # is cleared to nil, so the field's readers keep returning the declared
    # type while `valid?` reports the recorded type error. Keys are matched
    # against `field_names` (String and Symbol input
    # keys both — HTTP params are Strings; a later key wins when both
    # spellings are present, following hash order), so keys outside the
    # declaration are ignored: HTTP input can include keys the form does not
    # use, and an input key cannot overwrite `errors` because it is not a
    # field. A field the input does not include reads nil.
    #
    # @param values [Hash] the input hash
    # @return [Form]
    # @raise [ArgumentError] values is not a Hash (anything else is a
    #   caller bug, not empty input), or the form declares no fields
    # @example
    #   form = SignupForm.new(params)
    def initialize(values = {})
      raise ArgumentError, "form input must be a Hash, got #{values.class}" unless values.is_a?(Hash)
      @errors = Errors.new(self)
      @values = {}
      @attribute_type_errors = []
      @failed_type_attributes = []
      fields = self.class.field_names
      values.each do |key, value|
        write_attribute(key, value) if fields.include?(key.to_s)
      end
      check_attribute_types
      apply_defaults
      normalize
    end

    # Read a field value. Every form reader and the validation rules call this
    # method, so no method is called by a runtime name. A missing field returns
    # nil, and a field whose input failed the type check is cleared to nil (or
    # refilled by its declared default), so readers keep their declared type.
    #
    # @param name [Symbol, String] the field name (String accepted — the reader
    #   loop uses the names as written)
    # @return [untyped] the stored value, or nil when absent
    # @example a generated reader calls this method
    #   attribute :email, :string
    #   # gen/form_readers.rb: def email = read_attribute(:email)
    def read_attribute(name)
      @values[name.to_sym]
    end

    # Read every declared field in declaration order, with a Symbol key for
    # each field name. The value is what the form holds after it reads the
    # input, fills declared defaults, and runs `normalize` — a missing field
    # is nil, and a value keeps its type. Each call returns a new Hash, so a
    # later `write_attribute` cannot change an earlier result. This is the
    # form's whole-field Hash; a field named `attributes` is a normal field,
    # so use this method when you need every field.
    #
    # @return [Hash[Symbol, untyped]] field name => current value
    # @example
    #   SignupForm.new({ email: "a@b.test" }).to_h
    #   # => { email: "a@b.test", password: nil, password_confirmation: nil }
    def to_h
      attributes_hash
    end

    # Write a field value. There are no setters: spinel refuses an interpolated
    # `define_method` name, so writes are a plain call. The input copy and
    # `normalize` call this method. The type check reads the input values before
    # `normalize`; a write after `new` is not checked. A name outside
    # `field_names` is a caller bug and raises instead of storing a value no
    # reader can see. No dirty tracking.
    #
    # @param name [Symbol, String] the field name
    # @param value [untyped] the value to store
    # @return [untyped] value
    def write_attribute(name, value)
      unless self.class.field_names.include?(name.to_s)
        raise ArgumentError, "form.write_attribute: :#{name} is not a field of #{self.class.name}"
      end
      @values[name.to_sym] = value
    end

    # Clear the error list, add the type errors recorded from the input values,
    # then run this class's and its ancestors' validation rules, ancestors
    # first, in declaration order within each class,
    # and return whether the input is valid. Rule conditions (`if`/`unless`/`allow_nil`/
    # `allow_blank`) decide what each rule may report, and custom `validate`
    # methods run in the same order — so `errors.full_messages` reflects
    # declaration order, the ordered list a 422 body depends on. A field that
    # failed the type check skips its validation rules; its type error is the
    # only message for that field. Calling it again starts from an empty list.
    #
    # @return [bool]
    def valid?
      @errors = Errors.new(self)
      @attribute_type_errors.each do |entry|
        @errors.add(entry[0], :type, type_phrase: type_phrase(entry[1]))
      end
      chain = self.class.ancestors.map { |klass| klass.name }.reverse
      chain.each do |owner|
        VALIDATIONS.each do |entry|
          next unless entry[0] == owner
          if entry[1] == :custom
            guards = entry[4]
            if guards.is_a?(Hash)
              next if guards.key?(:if) && !send(guards[:if])
              next if guards.key?(:unless) && send(guards[:unless])
            end
            send(entry[2])
          else
            run_rule(entry[2], entry[3], entry[4])
          end
        end
      end
      @errors.empty?
    end

    # the current error list: empty until a rule or custom method fails,
    # replaced by every `valid?` call.
    #
    # @return [Errors]
    def errors
      @errors
    end

    # the display name a full message prefixes (`email` -> `Email`,
    # `password_confirmation` -> `Password confirmation`). Override to use
    # locale names.
    #
    # @param attribute [Symbol] the field name
    # @return [String]
    def human_attribute_name(attribute)
      attribute.to_s.humanize
    end

    # The input normalization method, called once from `new` after the type
    # check and before validation reads any value. Override it to trim,
    # downcase, or set defaults, but do not change an attribute's declared type.
    # A field whose input failed the type check reads nil (or its declared
    # default), never the wrong-typed input. A `to_s` on a declared String
    # changes the value after the type check saw the input; reject the wrong
    # input instead of converting it. Write with `write_attribute`; change
    # input values only, never write to the database.
    #
    # @return [void]
    def normalize
    end

    # Build the Hash that `to_h` returns; private on purpose so `to_h` is the
    # surface. A new Hash each call keeps the result independent of later
    # writes.
    #
    # @return [Hash[Symbol, untyped]] field name => current value
    def attributes_hash
      values = {}
      self.class.field_names.each do |name|
        values[name.to_sym] = read_attribute(name)
      end
      values
    end
    private :attributes_hash
  end
end
