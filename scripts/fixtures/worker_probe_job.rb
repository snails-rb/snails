class WorkerProbeJob < ActiveJob::Base
  def self.perform(data)
    File.write("tmp/worker-probe.txt", "ran:" + data.to_s)
  end
end
