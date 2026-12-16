class WorkerProbeJob < ActiveJob::Base
  def self.perform(data)
    routes = Snails::Main.routes_for(controller: "Snails::HealthController", action: "show").length
    File.write("tmp/worker-probe.txt", "ran:" + data.to_s + ":routes=" + routes.to_s)
  end
end
