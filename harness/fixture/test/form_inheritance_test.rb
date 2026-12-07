require_relative "support/form_test_base"

# Snails::Form declaration inheritance — a subclass inherits its base
# form's fields, defaults, rules, and message scope, ancestors first.
# A redeclaration in the subclass overrides type and default at the
# ancestor's field position.
class FormInheritanceTest < FormTestBase
  # Inherited projection: the child's field list is the base fields in
  # declaration order followed by its own, an inherited reader answers,
  # the child's redeclared default wins, and a redeclaration without a
  # default removes the base default.
  def test_inherited_fields_project_in_hierarchy_order
    assert_equal [ "account_id", "limit", "note", "query" ], FormInheritedChildForm.field_names
    assert_equal [ "account_id", "limit", "note", "query", "extra" ], FormInheritedGrandchildForm.field_names

    form = FormInheritedChildForm.new({ "account_id" => "7", "query" => "x" })
    assert_equal 7, form.account_id
    assert_equal "x", form.query
    assert_equal 99, form.limit
    assert_equal nil, form.note
    assert_equal [ :account_id, :limit, :note, :query ], form.to_h.keys
  end

  # Inherited rules: the base presence rule and the child's own rule
  # both report, base errors first.
  def test_inherited_rules_run_ancestors_first
    form = FormInheritedChildForm.new({})
    assert_equal false, form.valid?
    assert_equal [ "Account can't be blank", "Query can't be blank" ], form.errors.full_messages
  end

  # Inherited custom validate: a `validate` method declared on the base
  # runs on the child.
  def test_inherited_custom_validate_runs
    form = FormInheritedChildForm.new({ "account_id" => 1, "query" => "x", "note" => "closed" })
    assert_equal false, form.valid?
    assert_equal [ "Note is closed" ], form.errors.full_messages
  end

  # A rule declared on the child over an inherited field checks the
  # inherited field's value.
  def test_child_rule_over_inherited_field
    form = FormInheritedRulesChildForm.new({ "account_id" => 0 })
    assert_equal false, form.valid?
    assert_equal [ "Account must be greater than 0" ], form.errors.full_messages
  end

  # Override: a redeclared field takes the child's type, the base keeps
  # its own type and defaults, and the type check follows the child.
  def test_redeclaration_overrides_type_and_default
    assert_equal :string, FormInheritedOverrideForm.field_types[:account_id]
    assert_equal :integer, FormInheritedBaseForm.field_types[:account_id]

    overridden = FormInheritedOverrideForm.new({ "account_id" => 5 })
    assert_equal false, overridden.valid?
    assert_equal [ "Account must be a String" ], overridden.errors.full_messages

    base = FormInheritedBaseForm.new({ "account_id" => 5 })
    assert_equal true, base.valid?
    assert_equal 10, base.limit
    assert_equal "base note", base.note
  end

  # Inherited message scope: an unresolvable Symbol message on the
  # child resolves its key under the base's declared scope.
  def test_inherited_message_scope
    form = FormInheritedChildForm.new({ "account_id" => 1, "query" => "x", "note" => "scoped" })
    raised = nil
    begin
      form.valid?
    rescue ArgumentError => e
      raised = e
    end
    raise "expected ArgumentError from valid?" if raised.nil?
    assert_equal true, raised.message.include?("inherited_base.attributes.note.nickname_taken")
  end
end

FixtureRunner.run(FormInheritanceTest, [
  "test_inherited_fields_project_in_hierarchy_order",
  "test_inherited_rules_run_ancestors_first",
  "test_inherited_custom_validate_runs",
  "test_child_rule_over_inherited_field",
  "test_redeclaration_overrides_type_and_default",
  "test_inherited_message_scope"
])
