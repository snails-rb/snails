# frozen_string_literal: true

require "securerandom"

# The external half of logging: buffer records into batches and hand a batch
# over without letting a transport failure become an app failure.
#
# A batch flushes at `MAX_RECORDS` or once per `FLUSH_INTERVAL_SECONDS`; the HTTP
# call runs in `Snails::LogDeliveryJob`, never on a green thread.
module Snails
  class Logger
    class Delivery
      # The batch size that hands off without waiting for the clock.
      MAX_RECORDS = 100

      # How often the scheduler flushes the buffer, in seconds.
      FLUSH_INTERVAL_SECONDS = 1

      # A batch the transport refused. It carries the record count so the
      # local failure line says how much was dropped, not just that something
      # failed.
      class DroppedBatch < StandardError
        def initialize(count, cause)
          noun = count == 1 ? "record" : "records"
          @count = count
          super("dropped " + count.to_s + " " + noun + ": " + cause.class.to_s + ": " + cause.message)
        end

        # how many records were in the dropped batch.
        #
        # @return [Integer]
        def count
          @count
        end

        # how the local line reports the loss: records are gone.
        #
        # @return [Symbol] `:error`
        def severity
          :error
        end
      end

      # A batch the database lock kept out, now waiting for the next flush.
      # Nothing was lost, so the local line is a warning: the operator sees
      # the transport waiting, not a gap in the record stream.
      class RetainedBatch < StandardError
        def initialize(count)
          noun = count == 1 ? "record" : "records"
          @count = count
          super("transport busy — kept " + count.to_s + " " + noun + " for the next flush")
        end

        # how many records are waiting for the next flush.
        #
        # @return [Integer]
        def count
          @count
        end

        # how the local line reports the wait: nothing was lost.
        #
        # @return [Symbol] `:warn`
        def severity
          :warn
        end
      end

      def initialize
        @transport = nil
        @buffer = []
        @pending = []
        @buffer_lock = Mutex.new
        @delivery_lock = Mutex.new
        @flush_registered = false
        # One-shot note state: the first busy delivery after a successful one
        # reports locally; repeats stay quiet so a long stall does not write a
        # line per flush.
        @blocked = false
      end

      # the object that receives structured records.
      #
      # @return [untyped] the current transport, nil when delivery is local-only
      def transport
        @transport
      end

      # replace the record destination. The contract is `deliver(batch)` with
      # a `Batch`; nil disables remote delivery. The buffer belongs to the
      # process, not the transport, so a swap does not discard records already
      # waiting.
      #
      # @param value [untyped] an object answering `deliver`, or nil
      # @raise [ArgumentError] value is neither nil nor transport-like
      # @return [untyped] the assigned transport
      def transport=(value)
        if !value.nil? && !value.respond_to?(:deliver)
          raise ArgumentError, "Snails.logger.transport expects an object answering deliver, got " + value.class.name
        end

        @transport = value
      end

      # make this process's buffer its own: records buffered by the parent would
      # otherwise be sent by every child, and the inherited lock may be held by
      # a thread that does not exist here. The prefork servers call it as the
      # child's first statement, before the first record.
      #
      # @return [void]
      def after_fork
        @buffer_lock = Mutex.new
        @delivery_lock = Mutex.new
        @buffer = []
        @pending = []
        @blocked = false
        transport = @transport
        if !transport.nil? && transport.respond_to?(:after_fork)
          transport.after_fork
        end
      end

      # put the periodic flush callback on this process's scheduler.
      # `ActiveJob::Launcher.start` calls it once, before it spawns the loops,
      # so the registry is never written while the scheduler iterates it. The
      # flag makes a second call a no-op: a forked child inherits the callback
      # and the flag together, or neither.
      #
      # @return [void]
      def register_flush
        return if @flush_registered

        @flush_registered = true
        ActiveJob::Scheduler.register_interval(FLUSH_INTERVAL_SECONDS, ->(_occurrence) { Snails.logger.flush })
      end

      # append one record to the buffer and deliver the pending batches when
      # the buffer is full.
      #
      # A non-fatal transport failure is returned for the logger to report
      # locally. A busy database keeps the batch for the next flush (a warning,
      # not a loss); any other failure drops it. This object does not write the
      # local line and does not retry a real failure. Control and fatal
      # exceptions still propagate, matching the runtime's error boundary.
      #
      # @param record [Record] the record to buffer
      # @return [Exception, nil] the non-fatal outcome, nil on success or with
      #   no transport configured
      def deliver(record)
        return nil if @transport.nil?

        queued = false
        @buffer_lock.synchronize do
          @buffer << record
          if @buffer.length >= MAX_RECORDS
            @pending << batch_from(@buffer)
            @buffer = []
            queued = true
          end
        end
        return nil if !queued

        drain_pending
      end

      # deliver the current buffer now, even when it is not full. The
      # scheduler calls it every `FLUSH_INTERVAL_SECONDS`; a shutting-down
      # process may call it once more. With no transport the buffer is dropped:
      # the local lines already exist, and keeping the records would send them
      # to a transport configured later.
      #
      # @return [Exception, nil] the non-fatal outcome: a retained batch while
      #   the database is busy, a dropped batch when the transport refused,
      #   nil on success or with no transport configured
      def flush
        if @transport.nil?
          @buffer_lock.synchronize do
            @buffer = []
            @pending = []
          end
          return nil
        end

        @buffer_lock.synchronize do
          if !@buffer.empty?
            @pending << batch_from(@buffer)
            @buffer = []
          end
        end
        return nil if @pending.empty?

        drain_pending
      end

      # Send pending batches in order. A busy database keeps the current batch
      # at the front and stops this drain; the next flush retries it with the
      # same id. Any other failure drops that batch and stops, so the logger
      # reports one outcome per call.
      #
      # @return [Exception, nil] the retained or dropped batch, nil on success
      def drain_pending
        @delivery_lock.synchronize do
          loop do
            batch = nil
            @buffer_lock.synchronize { batch = @pending.first }
            break if batch.nil?

            begin
              Sqlx::Database.with_connection { @transport.deliver(batch) }
              @blocked = false
              @buffer_lock.synchronize { @pending.shift }
            rescue Exception => failure
              raise if Snails::ErrorBoundary.fatal?(failure)
              if failure.is_a?(Sqlx::Busy)
                return retain_note(batch)
              else
                @buffer_lock.synchronize { @pending.shift }
                return DroppedBatch.new(batch.size, failure)
              end
            end
          end
          nil
        end
      end

      # Build one batch with an id that survives a busy retry: the batch object
      # is kept, not re-created from its records.
      def batch_from(records)
        Batch.new(Process.pid.to_s + "-" + SecureRandom.hex(8), records)
      end

      # The one-shot busy warning. The batch stays at the front of @pending.
      def retain_note(batch)
        note = nil
        if !@blocked
          @blocked = true
          note = RetainedBatch.new(batch.size)
        end
        note
      end

      private :drain_pending, :batch_from, :retain_note
    end
  end
end
