class WorkerFatalJob < ActiveJob::Base
  def self.perform(data)
    raise NoMemoryError, "stop the worker process"
  end
end
