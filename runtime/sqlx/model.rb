module Sqlx
  # The model declaration surface: the enum factory a model calls in its class
  # body. The table and column declarations and the record-building factory
  # sit in Base's class body. Extended onto Base, so `enum` is a model class
  # method.
  module Model
    # Declares the model's enum mapping as one validated object in a constant:
    # the column it labels, then label => stored value.
    #
    # The column generator turns the declaration into the model's members —
    # the label reader, one predicate per label, and one bang writer per
    # label (when the table carries `updated_at`) — in the generated reader
    # module, as spelled out below. A member the model defines itself wins
    # over the generated one.
    #
    # @param column [Symbol, String] the integer column the labels name. The
    #   writer writes this column, so readers and writes cannot disagree about
    #   which column the declaration covers.
    # @param pairs [Hash{Symbol => Integer}] label => stored value, in
    #   declaration order. Non-empty, Symbol keys, Integer values, and unique
    #   values: anything else raises at load, while the mistake is still cheap
    #   to find.
    # @return [Enum] the validated declaration
    # @raise [ArgumentError] a column that is neither a Symbol nor a String,
    #   an empty declaration, a non-Symbol key, a non-Integer value, or a
    #   duplicated value (two labels sharing one stored value would alias
    #   each other silently)
    # @example standard implementation form — the members below are what the
    #   generator emits from the declaration. The predicate queries the
    #   declaration directly so an unknown label raises instead of the
    #   predicate answering false forever. The bang writer writes through the
    #   declaration's `writer`, then syncs the row's stored value so the same
    #   instance's predicates answer for the new state; it raises
    #   `RecordNotFound` when no row matches, before any sync.
    #   class Widget < Sqlx::Base
    #     STATUS = enum(:status, trialing: 0, active: 1, paused: 2)
    #
    #     def status = STATUS.label(read_attribute(:status))
    #     def trialing? = STATUS.label?(read_attribute(:status), :trialing)
    #     def trialing!
    #       STATUS.writer(table: "widgets").write!(id, :trialing)
    #       @attrs[:status] = STATUS.value(:trialing)
    #     end
    #   end
    def enum(column, pairs)
      Enum.new(column, pairs)
    end

  end
end
