# Entry index for the ActiveJob slice: the class-side enqueue API, the adapter
# queue adapter setting, the process health state, the shared execution scope,
# the default and DB-backed adapters, the worker, scheduler, and launcher.
#
# Load order is a contract: `trace` loads before `base` so the enqueue,
# schedule, and recurring entries can call it; `base` defines the module and the
# queue adapter setting; health and execution load before the adapters that call
# them; the background loops load before the launcher, and DB models resolve at
# call time.
require_relative "active_job/snails/trace"
require_relative "active_job/base"
require_relative "active_job/health"
require_relative "active_job/execution"
require_relative "active_job/process_queue"
require_relative "active_job/database_queue"
require_relative "active_job/worker"
require_relative "active_job/scheduler"
require_relative "active_job/launcher"
