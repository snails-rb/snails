# Fixed boot base — the requires every boot profile loads first, in this
# order: the time/date slices and the builtin extensions they enable. A
# require belongs here only when every profile loads it in the same order,
# whatever its entry is.
require_relative "../../snails/duration"
require_relative "../../snails/date_and_time/calculations"
require_relative "../../snails/time_zone"
require_relative "../../ext"
