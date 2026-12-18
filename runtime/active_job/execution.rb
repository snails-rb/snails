# The shared job execution boundary for the queue adapters. One place opens
# and closes the logger's job context and records the running job in the
# process health state, so a new adapter cannot forget either side.
module ActiveJob
  module Execution
    # run one job's execution frame while the logger and process health track
    # it. A queue adapter calls this around every job body instead of calling
    # `Snails::Logger::Context.begin_job` and `end_job` itself; the block owns
    # the job body and its failure records, and the ensure clears both frames
    # even when a control or fatal exception leaves the body.
    #
    # @param name [String] the job's class name
    # @param id [Integer, nil] the job id, when the adapter has one
    # @param attempt [Integer, nil] the attempt number, when the adapter has one
    # @return [void]
    def self.run(name, id, attempt)
      Snails::Logger::Context.begin_job(name, id, attempt)
      Health.begin_job(name, id)
      begin
        yield
      ensure
        Health.end_job
        Snails::Logger::Context.end_job
      end
    end
  end
end
