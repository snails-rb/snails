require_relative "test_helper"
require_relative "harness_runner"

# spinel capability contracts at the pinned compiler. These cases pin the
# inheritance and reflection facts the framework's per-class declaration
# design relies on; they are not app API. When the pin changes, a failure
# here means the capability boundary moved.
#
# method_missing is deliberately absent: it works for an instance call, but
# its global fallback changes inference for unrelated core methods in the
# shared bundle (RBS seed contradictions). It is verified by a standalone
# probe and recorded in docs/spinel-lang.md instead.
class SpinelCapabilityTest < TestBase
  # The inherited hook runs when a subclass is defined, before the subclass
  # body, and can copy class state onto the subclass.
  def test_inherited_hook_copies_class_state
    assert_equal "inherited", SpinelCapabilityChild.label
  end

  # Ancestors and class names are readable: a registry can filter entries by
  # the declaring class and thereby inherit base declarations.
  def test_ancestors_filter_registry
    assert_equal [ :title, :account_id ], SpinelCapabilityFields.field_names
  end

  # instance_variable_get/set work with a literal name on an instance.
  def test_literal_instance_variable_read_and_write
    value = SpinelCapabilityIvar.new
    assert_equal 1, value.instance_variable_get(:@value)
    value.instance_variable_set(:@value, 2)
    assert_equal 2, value.value
  end

  # A class-body class_eval block defines an instance method.
  def test_class_body_class_eval_defines_method
    assert_equal 1, SpinelCapabilityEval.new.value
  end

  # A simple super do block reaches the parent method and runs its block.
  def test_super_do_runs
    assert_equal 1, SpinelCapabilitySuperChild.new.value
  end

  # Reopening a class and redefining a method keeps the last definition.
  def test_reopen_last_definition_wins
    assert_equal 2, SpinelCapabilityReopen.new.value
  end

  # The included hook runs at include time and can register on the
  # including class through a class method call on the hook argument.
  def test_included_hook_registers_on_including_class
    assert_equal [ :ensure_login ], SpinelCapabilityHookChild.hook_filters
    assert_equal [], SpinelCapabilityHookBase.hook_filters
  end

end

class SpinelCapabilityBase
  def self.inherited(sub)
    sub.instance_variable_set(:@label, "inherited")
  end

  def self.label = @label
end

class SpinelCapabilityChild < SpinelCapabilityBase
end

class SpinelCapabilityRegistry
  REG = []

  def self.attribute(name)
    REG << [ self.name, name ]
  end

  def self.field_names
    names = []
    chain = ancestors.map { |klass| klass.name }
    REG.each do |entry|
      names << entry[1] if chain.include?(entry[0])
    end
    names
  end
end

class SpinelCapabilityForm < SpinelCapabilityRegistry
end

class SpinelCapabilityFields < SpinelCapabilityForm
  attribute :title
end

SpinelCapabilityForm.attribute :account_id

class SpinelCapabilityIvar
  def initialize
    @value = 1
  end

  def value = @value
end

class SpinelCapabilityEval
  class_eval do
    def value = 1
  end
end

class SpinelCapabilitySuperBase
  def value
    yield
  end
end

class SpinelCapabilitySuperChild < SpinelCapabilitySuperBase
  def value
    super do
      1
    end
  end
end

class SpinelCapabilityReopen
  def value = 1
end

class SpinelCapabilityReopen
  def value = 2
end

class SpinelCapabilityHookBase
  HOOK_REG = []

  def self.register_filter(name)
    HOOK_REG << [self.name, name]
  end

  def self.hook_filters
    names = []
    HOOK_REG.each do |entry|
      names << entry[1] if entry[0] == name
    end
    names
  end
end

module SpinelCapabilityHookModule
  def self.included(base)
    base.register_filter(:ensure_login)
  end
end

class SpinelCapabilityHookChild < SpinelCapabilityHookBase
  include SpinelCapabilityHookModule
end

FixtureRunner.run(SpinelCapabilityTest, [
  "test_inherited_hook_copies_class_state",
  "test_ancestors_filter_registry",
  "test_literal_instance_variable_read_and_write",
  "test_class_body_class_eval_defines_method",
  "test_super_do_runs",
  "test_reopen_last_definition_wins",
  "test_included_hook_registers_on_including_class"
])
