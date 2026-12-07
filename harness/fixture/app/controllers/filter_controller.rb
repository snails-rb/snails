# before_action dialect target — the test below drives
# run_before_filters on instances. Registration, send dispatch, halt,
# only/except gating, inherited registration, hierarchy order, exact
# duplicates, and override-to-disable are exercised through these
# controllers. There is no per-controller dispatch case: a controller
# defines its filter methods and registers their names.

class HarnessPlainController < ApplicationController
  before_action :mark_ran

  def mark_ran
    @ran = true
  end

  def filter_ran?
    !@ran.nil?
  end
end

class HarnessHaltController < ApplicationController
  before_action :halt_filter
  before_action :mark_ran

  def halt_filter
    render("denied", status: :unauthorized)
  end

  def mark_ran
    @ran = true
  end

  def filter_ran?
    !@ran.nil?
  end
end

# Registered name with no matching method — method dispatch must fail with
# a clear error (NoMethodError), not silently skip the filter.
class HarnessMissingMethodController < ApplicationController
  before_action :unmapped_filter
end

# only: gate — the first filter runs on create only, the second on
# every action.
class HarnessOnlyController < ApplicationController
  before_action :mark_create, only: :create
  before_action :mark_all

  def mark_create
    @create_ran = true
  end

  def mark_all
    @all_ran = true
  end

  def create_ran?; !@create_ran.nil?; end
  def all_ran?; !@all_ran.nil?; end
end

# only: gated halt — the filter renders on create, so the later
# filter never runs.
class HarnessOnlyHaltController < ApplicationController
  before_action :halt_filter, only: :create
  before_action :mark_ran

  def halt_filter
    render("denied", status: :unauthorized)
  end

  def mark_ran
    @ran = true
  end

  def filter_ran?
    !@ran.nil?
  end
end

# except: gate — runs everywhere but the excluded action.
class HarnessExceptController < ApplicationController
  before_action :mark_all, except: :show

  def mark_all
    @all_ran = true
  end

  def all_ran?; !@all_ran.nil?; end
end

# The filter method lives on the parent; the child registers the name.
class HarnessParentController < ApplicationController
  def shared_filter
    @shared = true
  end

  def shared_ran?
    !@shared.nil?
  end
end

class HarnessChildController < HarnessParentController
  before_action :shared_filter
end

# Inherited registration: the parent registers and defines the filter; the
# child registers nothing of its own for it.
class HarnessFilterParentController < ApplicationController
  before_action :mark_parent

  def mark_parent
    @order = 1
  end

  def order_value = @order
end

class HarnessFilterChildController < HarnessFilterParentController
  before_action :mark_child

  def mark_child
    @order = 2
  end
end

# Inherited halt: the parent's inherited filter renders, so the child's own
# filter never runs.
class HarnessHaltParentController < ApplicationController
  before_action :halt_parent_filter

  def halt_parent_filter
    render("denied", status: :unauthorized)
  end
end

class HarnessHaltChildController < HarnessHaltParentController
  before_action :mark_child_after_halt

  def mark_child_after_halt
    @child_ran = true
  end

  def child_ran?
    !@child_ran.nil?
  end
end

# Exact duplicate: parent and child register the same name with the same
# conditions — the filter runs once.
class HarnessDupParentController < ApplicationController
  before_action :count_filter

  def count_filter
    if @count.nil?
      @count = 1
    else
      @count = 2
    end
  end

  def count_is_one?
    @count == 1
  end

  def count_is_two?
    @count == 2
  end
end

class HarnessDupChildController < HarnessDupParentController
  before_action :count_filter
end

# Override disables: the child replaces the inherited filter method with
# an empty body.
class HarnessGuardParentController < ApplicationController
  before_action :guard_filter

  def guard_filter
    @guarded = true
  end

  def guarded?
    !@guarded.nil?
  end
end

class HarnessGuardChildController < HarnessGuardParentController
  def guard_filter
  end
end

# Late registration: dedicated to the live-lookup test, which registers on
# the parent after both classes are defined.
class HarnessLateParentController < ApplicationController
  def late_filter
    @late = true
  end

  def late_ran?
    !@late.nil?
  end
end

class HarnessLateChildController < HarnessLateParentController
end
