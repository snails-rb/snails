require_relative "support/form_test_base"

# Snails::Form attribute contracts — declarations, readers, defaults, types, and the field boundary.
class FormAttributeTest < FormTestBase
  # Input projection: String and Symbol keys both land on the fields,
  # a key outside the declared attributes never enters the form (unknown HTTP keys, and
  # framework state like `errors`), the reader answers through
  # read_attribute, and anything that is not a Hash is a caller bug —
  # it raises.
  def test_projects_declared_fields
    form = FormSignupForm.new({ "email" => "a@b.test", :password => "password", "device_uuid" => "ignored", "errors" => "clobber" })
    assert_equal [ "email", "password", "password_confirmation" ], FormSignupForm.field_names
    names = FormSignupForm.field_names
    names << "ghost"
    assert_equal [ "email", "password", "password_confirmation" ], FormSignupForm.field_names
    assert_equal "a@b.test", form.email
    assert_equal "password", form.password
    assert_equal nil, form.password_confirmation
    assert_equal nil, form.read_attribute(:device_uuid)
    begin
      form.write_attribute(:device_uuid, "x")
      raise "expected ArgumentError for an undeclared write"
    rescue ArgumentError => e
      assert_equal true, e.message.include?("is not a field")
    end
    assert_equal true, form.errors.is_a?(Snails::Form::Errors)
    assert_equal 0, form.errors.size
    begin
      FormSignupForm.send(:new, "a@b.test")
      raise "expected ArgumentError for a non-Hash input"
    rescue ArgumentError => e
      assert_equal true, e.message.include?("must be a Hash")
    end
  end

  # A form without fields is refused at construction with the declaration
  # line to copy — not a bare NameError.
  def test_form_without_fields_is_refused
    assert_argument_error("must declare attributes") do
      FormNoFields.new({})
    end
  end

  # Input projection: when the input carries both "email" and :email,
  # the later spelling wins (hash order); the form never keeps two
  # copies of one field.
  def test_key_spelling_last_wins
    symbol_then_string = FormSignupForm.new({ :email => "symbol@example.test", "email" => "string@example.test" })
    assert_equal "string@example.test", symbol_then_string.email

    string_then_symbol = FormSignupForm.new({ "email" => "string@example.test", :email => "symbol@example.test" })
    assert_equal "symbol@example.test", string_then_symbol.email
  end

  # The engine and declaration internals are private where they are
  # defined: the instance engine behind valid?, the message resolver
  # behind add, and the declaration checks on the form owner. The
  # public entry points are valid? / errors.add / validates.
  def test_private_helpers_not_reachable
    form = FormSignupForm.new({})
    begin
      form.run_rule(:email, :presence, true)
      raise "expected run_rule to be private"
    rescue NoMethodError
    end
    begin
      form.check_attribute_types
      raise "expected check_attribute_types to be private"
    rescue NoMethodError
    end
    begin
      form.errors.resolve_message(:email, :blank, {})
      raise "expected resolve_message to be private"
    rescue NoMethodError
    end
    begin
      Snails::Form.check_rule_options(:presence, true)
      raise "expected check_rule_options to be private"
    rescue NoMethodError
    end
    begin
      Snails::Form.merge_rule_options(true, {})
      raise "expected merge_rule_options to be private"
    rescue NoMethodError
    end
  end

  # The attribute declarations supply the field names and types; the literal
  # reader lines supply the readers here.
  def test_attribute_declaration_names_fields_and_types
    assert_equal [ "service", "count", "received_at", "payload", "tags" ], FormAttributeForm.field_names
    types = FormAttributeForm.field_types
    assert_equal :string, types[:service]
    assert_equal :integer, types[:count]
    assert_equal :time, types[:received_at]
    assert_equal :hash, types[:payload]
    assert_equal :array, types[:tags]

    form = FormAttributeForm.new(attribute_row)
    assert_equal "svc", form.service
    assert_equal 1, form.count
    assert_equal true, form.valid?
  end

  # A type error is reported before the format rule, and the field's validation
  # rules are skipped: a Float service would also fail format if it ran on a
  # converted string.
  def test_attribute_type_error_precedes_format_rule
    form = FormAttributeForm.new(attribute_row("service" => 1.5))
    assert_equal false, form.valid?
    assert_equal [ "Service must be a String" ], form.errors.full_messages
  end

  # An Integer attribute accepts a decimal String and stores the Integer; a
  # non-decimal String is a type error, not a silent to_i.
  def test_attribute_integer_accepts_decimal_string
    cast = FormAttributeForm.new(attribute_row("count" => "42"))
    assert_equal 42, cast.count
    assert_equal true, cast.valid?

    invalid = FormAttributeForm.new(attribute_row("count" => "4x"))
    assert_equal false, invalid.valid?
    assert_equal [ "Count must be an Integer" ], invalid.errors.full_messages
  end

  # A Float attribute accepts a Float, an Integer, or a numeric String and
  # stores the Float; a non-numeric value gets the type error before the
  # format rule.
  def test_attribute_float_accepts_numbers_and_numeric_strings
    assert_equal :float, FormFloatAttributeForm.field_types[:ratio]

    float = FormFloatAttributeForm.new({ "ratio" => 0.5 })
    assert_equal true, float.valid?
    assert_equal 0.5, float.ratio
    assert_equal true, float.ratio.is_a?(Float)

    integer = FormFloatAttributeForm.new({ "ratio" => 1 })
    assert_equal true, integer.valid?
    assert_equal 1.0, integer.ratio
    assert_equal true, integer.ratio.is_a?(Float)

    numeric = FormFloatAttributeForm.new({ "ratio" => "1e3" })
    assert_equal true, numeric.valid?
    assert_equal 1000.0, numeric.ratio
    assert_equal true, numeric.ratio.is_a?(Float)

    wrong = FormFloatAttributeForm.new({ "ratio" => "half" })
    assert_equal false, wrong.valid?
    assert_equal [ "Ratio must be a Float" ], wrong.errors.full_messages

    blank = FormFloatAttributeForm.new({ "ratio" => "" })
    assert_equal false, blank.valid?
    assert_equal [ "Ratio can't be blank" ], blank.errors.full_messages
  end

  # The hash, array, and time types reject the wrong class, including an empty
  # value of the other type.
  def test_attribute_hash_array_and_time_types
    hash = FormAttributeForm.new(attribute_row("payload" => []))
    assert_equal false, hash.valid?
    assert_equal [ "Payload must be a Hash" ], hash.errors.full_messages

    array = FormAttributeForm.new(attribute_row("tags" => {}))
    assert_equal false, array.valid?
    assert_equal [ "Tags must be an Array" ], array.errors.full_messages

    time = FormAttributeForm.new(attribute_row("received_at" => "2026-12-03 00:00:00"))
    assert_equal false, time.valid?
    assert_equal [ "Received at must be a Time" ], time.errors.full_messages
  end

  # The type check runs before normalize: a to_s in normalize changes the
  # stored value but leaves the type error on the form.
  def test_attribute_normalize_cannot_hide_input_type
    form = FormAttributeNormalizeForm.new({ "service" => 123 })
    assert_equal "123", form.service
    assert_equal false, form.valid?
    assert_equal [ "Service must be a String" ], form.errors.full_messages
  end

  # Nil and a blank String for a non-String type are treated as missing input:
  # the type check skips them and presence reports the required field.
  def test_attribute_nil_and_blank_are_missing
    form = FormAttributeForm.new(attribute_row(
      "service" => nil,
      "count" => nil,
      "received_at" => nil,
      "payload" => nil,
      "tags" => nil
    ))
    assert_equal false, form.valid?
    assert_equal [
      "Service can't be blank",
      "Count can't be blank",
      "Payload can't be blank",
    ], form.errors.full_messages

    blank = FormAttributeForm.new(attribute_row(
      "count" => "",
      "received_at" => "",
      "payload" => "  ",
      "tags" => ""
    ))
    assert_equal false, blank.valid?
    assert_equal [
      "Count can't be blank",
      "Payload can't be blank",
    ], blank.errors.full_messages
  end

  # A Boolean attribute reads the four wire spellings and already-boolean
  # values, and rejects every other spelling as a type error.
  def test_attribute_boolean_reads_wire_spellings
    assert_equal true, FormBooleanDefaultForm.new({ "include_internal" => "true" }).include_internal
    assert_equal true, FormBooleanDefaultForm.new({ "include_internal" => "1" }).include_internal
    assert_equal false, FormBooleanDefaultForm.new({ "include_internal" => "false" }).include_internal
    assert_equal false, FormBooleanDefaultForm.new({ "include_internal" => "0" }).include_internal
    assert_equal true, FormBooleanDefaultForm.new({ "include_internal" => true }).include_internal
    assert_equal false, FormBooleanDefaultForm.new({ "include_internal" => false }).include_internal

    invalid = FormBooleanDefaultForm.new({ "include_internal" => "yes" })
    assert_equal false, invalid.valid?
    assert_equal [ "Include internal must be a Boolean" ], invalid.errors.full_messages
  end

  # A declared default fills the field when the input leaves it nil: absent,
  # an explicit nil, and a blank String for a non-String type. An explicit
  # value wins, and a blank String for a String attribute is a value.
  def test_attribute_default_fills_missing_input
    absent = FormBooleanDefaultForm.new({})
    assert_equal false, absent.include_internal
    assert_equal 50, absent.limit
    assert_equal nil, absent.note
    assert_equal true, absent.valid?

    explicit_nil = FormBooleanDefaultForm.new({ "limit" => nil, "include_internal" => nil })
    assert_equal 50, explicit_nil.limit
    assert_equal false, explicit_nil.include_internal

    blank = FormBooleanDefaultForm.new({ "limit" => "" })
    assert_equal 50, blank.limit

    explicit = FormBooleanDefaultForm.new({ "limit" => "0" })
    assert_equal 0, explicit.limit

    blank_string = FormBooleanDefaultForm.new({ "note" => "" })
    assert_equal "", blank_string.note
  end

  # `to_h` returns the declared fields in declaration order: a default is
  # filled, a missing field is nil, normalize has run, the JSON Hash keeps its
  # keys and values, and each call returns a new Hash.
  def test_to_h_reads_declared_fields
    absent = FormBooleanDefaultForm.new({})
    assert_equal [ :include_internal, :limit, :note ], absent.to_h.keys
    assert_equal false, absent.to_h[:include_internal]
    assert_equal 50, absent.to_h[:limit]
    assert_equal nil, absent.to_h[:note]

    signup = FormSignupForm.new({ "email" => "  A@B.TEST  " })
    assert_equal "a@b.test", signup.to_h[:email]
    assert_equal nil, signup.to_h[:password]

    bag = { "http.method" => "GET" }
    form = FormAttributeForm.new(attribute_row("payload" => bag))
    values = form.to_h
    assert_equal bag, values[:payload]
    assert_equal "svc", values[:service]
    assert_equal 1, values[:count]
    assert_equal [ :service, :count, :received_at, :payload, :tags ], values.keys

    values[:service] = "changed"
    assert_equal "svc", form.to_h[:service]
  end

  # `to_h` would be replaced by a field reader, so the declaration rejects it
  # and adds nothing. `attributes` is not a form method; its own case follows.
  def test_attribute_declaration_rejects_form_api_names
    before = FormAttributeDeclarationForm.field_names
    assert_argument_error("is reserved") do
      FormAttributeDeclarationForm.attribute(:to_h, :string)
    end
    assert_equal before, FormAttributeDeclarationForm.field_names
  end

  # `attributes` is a normal field name now: its reader returns the field and
  # `to_h` still returns every declared field. An app form generates the reader
  # from the declaration; this fixture spells it out.
  def test_attributes_is_a_normal_field_name
    form = FormAttributesFieldForm.new({ "attributes" => "a=b", "name" => "x" })
    assert_equal "a=b", form.attributes
    assert_equal({ attributes: "a=b", name: "x" }, form.to_h)
  end

  # Each bad declaration raises at the call and adds nothing.
  def test_attribute_declaration_rejects_bad_input
    before = FormAttributeDeclarationForm.field_names

    assert_argument_error("already declared") do
      FormAttributeDeclarationForm.attribute(:name, :string)
    end
    assert_argument_error("unknown type") do
      FormAttributeDeclarationForm.attribute(:other, :symbol)
    end
    assert_argument_error("Symbol name") do
      FormAttributeDeclarationForm.attribute("other", :string)
    end
    assert_argument_error("Symbol type") do
      FormAttributeDeclarationForm.attribute(:other, "string")
    end
    assert_argument_error("no option") do
      FormAttributeDeclarationForm.attribute(:other, :string, require: true)
    end
    assert_argument_error("must not be nil") do
      FormAttributeDeclarationForm.attribute(:other, :string, default: nil)
    end
    assert_argument_error("is not a String") do
      FormAttributeDeclarationForm.attribute(:other, :string, default: 1)
    end
    assert_argument_error("is not an Integer") do
      FormAttributeDeclarationForm.attribute(:other, :integer, default: "1")
    end
    assert_argument_error("is not a Boolean") do
      FormAttributeDeclarationForm.attribute(:other, :boolean, default: "false")
    end
    assert_argument_error("is not a Float") do
      FormAttributeDeclarationForm.attribute(:other, :float, default: 1)
    end

    assert_equal before, FormAttributeDeclarationForm.field_names
  end
end

FixtureRunner.run(FormAttributeTest, [
  "test_projects_declared_fields",
  "test_form_without_fields_is_refused",
  "test_key_spelling_last_wins",
  "test_private_helpers_not_reachable",
  "test_attribute_declaration_names_fields_and_types",
  "test_attribute_type_error_precedes_format_rule",
  "test_attribute_integer_accepts_decimal_string",
  "test_attribute_float_accepts_numbers_and_numeric_strings",
  "test_attribute_hash_array_and_time_types",
  "test_attribute_normalize_cannot_hide_input_type",
  "test_attribute_nil_and_blank_are_missing",
  "test_attribute_boolean_reads_wire_spellings",
  "test_attribute_default_fills_missing_input",
  "test_attributes_and_to_h_read_declared_fields",
  "test_attribute_declaration_rejects_form_api_names",
  "test_attribute_declaration_rejects_bad_input"
])
