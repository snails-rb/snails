# The dispatcher calls a route's action by a runtime symbol. A selected
# test bundle can carry one case file without the files that used to widen
# the call's receiver to a poly of controller classes, and the inlined send
# then loses the class's action arms (NoMethodError at run time). This list
# is never called: each lambda gives the compiler a concrete process_action
# receiver per controller, so every action arm is emitted in any selection.
DISPATCH_BACKSTOP = [
  -> { Snails::HealthController.new.process_action(:show) },
  -> { HarnessBoomController.new.process_action(:cast_error) },
  -> { HarnessCurrentProbeController.new.process_action(:show) },
  -> { HarnessDbProbeController.new.process_action(:show) },
  -> { HarnessTraceProbeController.new.process_action(:show) },
  -> { HarnessBodyParamsController.new.process_action(:show) },
  -> { HarnessRequestProbeController.new.process_action(:show) },
  -> { HarnessCookieController.new.process_action(:read) },
  -> { HarnessAuthProbeController.new.process_action(:show) },
  -> { HarnessTraceTreeController.new.process_action(:show) },
]
