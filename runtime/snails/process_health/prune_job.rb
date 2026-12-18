# Process health retention: delete old process rows and their loop rows in
# bounded batches. Worker processes register this core job once on their
# scheduler; the occurrence key deduplicates the run across worker processes
# so one job owns the sweep.
module Snails
  module ProcessHealth
    class PruneJob < ActiveJob::Base
      # How long a stopped process row and a stale process row are kept.
      RETENTION = 7.days

      # The most process rows one delete removes; the pass repeats while a
      # full batch comes back so a backlog never holds one long write lock.
      PRUNE_BATCH_SIZE = 1000

      # one prune run: stale and stopped process rows past the retention
      # window go with their loop rows. Carries no payload.
      #
      # @param data [Object, nil] unused — a recurring job carries none
      # @return [void]
      def self.perform(data)
        before = RETENTION.ago
        while true
          deleted = ProcessRecord.prune_before!(before, limit: PRUNE_BATCH_SIZE)
          break if deleted < PRUNE_BATCH_SIZE
        end
      end
    end
  end
end
